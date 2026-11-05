defmodule Chathams.Scan.Cuts do
  @moduledoc """
  Chooses how to cut the ink of a page and recognises the pieces.

  For a digit box with joined glyphs it tries one cut at every inner column at
  least 6 px from an edge, and two cuts when the blob is at least 1.8 times
  wider than tall. A cut scores the sum of top-1 log probabilities of its
  pieces minus 0.30 per cut. The whole blob wins when no cut beats it. Sid
  cells are single glyphs and get no cut search.

  All candidate pieces of a page, for both heads, go through one
  `Chathams.Scan.Cnn.probabilities/2` call per head. The module decides cuts
  and returns characters with scores. A component that `Chathams.Scan.Ink`
  marks as the decimal point is left out of the cut search and the recognition.

  Deliberately does not assemble amounts, place the decimal point, or compare
  scores with the review threshold. `Chathams.Scan.Ink` marks the decimal
  component and the reader joins the result.
  """

  alias Chathams.Scan.Cnn
  alias Chathams.Scan.Ink

  @typedoc """
  One recognised glyph, in x order, with its left edge in pixels of the source
  crop.
  """
  @type glyph :: %{char: String.t(), score: float(), x_px: non_neg_integer()}

  @typedoc """
  The recognition of one ink read.

  `cuts` are the source-crop pixel columns where a blob was split, empty when
  the blob was read whole. `glyphs` are the recognised pieces, empty for an
  empty box. `score` is the lowest glyph score, or nil when there is no glyph.
  """
  @type result :: %{cuts: [pos_integer()], glyphs: [glyph()], score: float() | nil}

  @doc """
  Recognises the ink items of one page in one batched CNN call per head.

  `items` is a list of `{head, ink}` in the order the caller wants results. A
  `:digits` head serves price and cash paid boxes; an `:alphanumeric` head
  serves sid cells. Empty ink returns an empty result without reaching the
  CNN.

  Options:

    * `:cut_penalty` - the score subtracted per cut, default 0.30.
  """
  @spec search(items :: [{Cnn.head(), Ink.t()}], opts :: keyword()) :: [result()]
  def search(items, opts \\ []) when is_list(items) do
    penalty = Keyword.get(opts, :cut_penalty, 0.30)

    plans =
      items
      |> Enum.with_index()
      |> Enum.map(fn {{head, ink}, index} -> prepare(index, head, ink) end)

    pieces =
      plans
      |> Enum.flat_map(fn %{blobs: blobs, head: head} ->
        for blob <- blobs, {_cuts, partition} <- blob.partitions, span <- partition, into: %{} do
          {{head, blob.reference, span}, piece_image(blob.component, span)}
        end
      end)

    predictions = predict(pieces)

    Enum.map(plans, fn plan -> recognise(plan, predictions, penalty) end)
  end

  # Builds the candidate partitions of every blob of one item. A partition is
  # a non-empty list of `{start, end}` column spans of the blob image.
  defp prepare(index, head, %Ink{} = ink) do
    blobs =
      ink.components
      |> Enum.reject(& &1.decimal_point?)
      |> Enum.with_index()
      |> Enum.map(fn {component, blob_index} ->
        %{
          reference: {index, blob_index},
          component: component,
          partitions: partitions(head, component)
        }
      end)

    %{index: index, head: head, blobs: blobs}
  end

  defp partitions(:alphanumeric, component) do
    [{[], [{0, component.width_px}]}]
  end

  defp partitions(:digits, component) do
    width = component.width_px
    height = component.height_px
    columns = cut_columns(component)

    singles =
      for column <- columns do
        {[], [{0, column}, {column, width}]}
      end

    doubles =
      if width >= 1.8 * height do
        for first <- columns, second <- columns, first < second, second - first >= 6 do
          {[], [{0, first}, {first, second}, {second, width}]}
        end
      else
        []
      end

    ([{[], [{0, width}]}] ++ singles ++ doubles)
    |> Enum.filter(fn {_cuts, partition} ->
      whole?(partition) or Enum.all?(partition, &ink_span?(component, &1))
    end)
    |> Enum.map(fn {_cuts, partition} -> {cuts_of(partition), partition} end)
  end

  # A lone blob is always a candidate; split pieces must be wide enough to
  # hold a glyph.
  defp whole?([{0, _width}]), do: true
  defp whole?(_partition), do: false

  # Cuts sit on the valleys of the column ink profile, at least 6 px from an
  # edge. That is the inner-column search trimmed to columns a glyph boundary
  # can be on, which keeps the candidate set and the CNN batch small.
  defp cut_columns(component) do
    width = component.width_px

    if width >= 13 do
      profile = column_profile(component)
      max = Enum.max(profile, fn -> 0 end)
      valleys = Enum.filter(6..(width - 7)//1, &valley?(profile, &1, max))

      case valleys do
        [] -> Enum.to_list(6..(width - 7)//1)
        valleys -> valleys
      end
    else
      []
    end
  end

  defp column_profile(component) do
    flat = component.image |> Nx.to_flat_list() |> List.to_tuple()
    width = component.width_px
    height = component.height_px

    for column <- 0..(width - 1) do
      Enum.count(0..(height - 1), fn row -> elem(flat, row * width + column) > 0 end)
    end
  end

  defp valley?(profile, column, max) do
    here = Enum.at(profile, column)
    here < max and here <= Enum.at(profile, column - 2) and here <= Enum.at(profile, column + 2)
  end

  defp cuts_of(partition) do
    partition |> Enum.drop(-1) |> Enum.map(&elem(&1, 1))
  end

  defp ink_span?(component, {start, finish}) do
    finish > start and
      component.image
      |> Nx.slice([0, start], [component.height_px, finish - start])
      |> Nx.sum()
      |> Nx.to_number() > 0
  end

  defp predict(pieces) do
    pieces
    |> Enum.group_by(fn {{head, _reference, _span}, _image} -> head end)
    |> Enum.reduce(%{}, fn {head, entries}, acc ->
      Map.merge(acc, predict_head(head, entries))
    end)
  end

  defp predict_head(head, entries) do
    images = Enum.map(entries, fn {_reference, image} -> Cnn.preprocess(image) end)
    probabilities = Cnn.probabilities(head, Nx.stack(images))
    classes = Cnn.classes(head)
    rows = batch_rows(probabilities)

    entries
    |> Enum.map(fn {reference, _image} -> reference end)
    |> Enum.zip(rows)
    |> Map.new(fn {reference, row} -> {reference, best_prediction(row, classes)} end)
  end

  # The most likely class of one probability row, with its probability.
  defp best_prediction(row, classes) do
    {probability, index} =
      row |> Enum.with_index() |> Enum.max_by(fn {value, _index} -> value end)

    {Enum.at(classes, index), probability}
  end

  defp piece_image(component, {start, finish}) do
    Nx.slice(component.image, [0, start], [component.height_px, finish - start])
  end

  defp recognise(plan, predictions, penalty) do
    blobs =
      Enum.map(plan.blobs, fn blob ->
        best =
          blob.partitions
          |> Enum.map(fn {_cuts, partition} ->
            {score(plan, blob, partition, predictions, penalty), partition}
          end)
          |> Enum.max_by(fn {value, partition} -> {value, -length(partition)} end, fn ->
            {0.0, [{0, blob.component.width_px}]}
          end)

        {_score, partition} = best
        {blob, partition}
      end)

    glyphs =
      blobs
      |> Enum.flat_map(fn {blob, partition} ->
        Enum.map(partition, fn {start, _finish} = span ->
          {char, probability} = Map.fetch!(predictions, {plan.head, blob.reference, span})
          %{char: char, score: probability, x_px: blob.component.x_px + start}
        end)
      end)
      |> Enum.sort_by(& &1.x_px)

    cuts =
      blobs
      |> Enum.flat_map(fn {blob, partition} ->
        partition
        |> Enum.drop(-1)
        |> Enum.map(fn {_start, finish} -> blob.component.x_px + finish end)
      end)

    %{
      cuts: cuts,
      glyphs: glyphs,
      score: glyphs |> Enum.map(& &1.score) |> Enum.min(fn -> nil end)
    }
  end

  defp score(plan, blob, partition, predictions, penalty) do
    partition
    |> Enum.map(fn span ->
      {_char, probability} = Map.fetch!(predictions, {plan.head, blob.reference, span})
      :math.log(max(probability, 1.0e-12))
    end)
    |> Enum.sum()
    |> Kernel.-(penalty * (length(partition) - 1))
  end

  defp batch_rows(probabilities) do
    {rows, columns} = Nx.shape(probabilities)

    probabilities
    |> Nx.to_flat_list()
    |> Enum.chunk_every(columns)
    |> Enum.take(rows)
  end
end
