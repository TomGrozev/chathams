defmodule Chathams.EmnistFixtures do
  @moduledoc """
  Reads the EMNIST test glyphs kept in `test/fixtures/emnist`.

  Each fixture holds one test glyph per class, taken from the EMNIST test
  split: ten digits and twenty-six letters. The dataset itself is not
  committed; the training task downloads it.
  """

  @dir Path.expand("../fixtures/emnist", __DIR__)

  @type glyph :: {label :: non_neg_integer(), image :: Nx.Tensor.t()}

  @doc """
  Returns one `{label, image}` pair per class of the fixture.

  The digit labels are 0 to 9. The letter labels are 1 to 26, as in the
  EMNIST letters split, so `1` is `A`.
  """
  @spec glyphs(:digits | :letters) :: [glyph()]
  def glyphs(head) when head in [:digits, :letters] do
    {_count, height, width, images} = read_idx3(Path.join(@dir, "#{head}-images.idx3"))
    labels = read_idx1(Path.join(@dir, "#{head}-labels.idx1"))

    labels
    |> Enum.with_index()
    |> Enum.map(fn {label, index} ->
      offset = index * height * width
      image = binary_part(images, offset, height * width)
      {label, image |> Nx.from_binary(:u8) |> Nx.reshape({height, width})}
    end)
  end

  defp read_idx3(path) do
    <<0, 0, 8, 3, count::32, height::32, width::32, images::binary>> = File.read!(path)
    {count, height, width, images}
  end

  defp read_idx1(path) do
    <<0, 0, 8, 1, count::32, labels::binary>> = File.read!(path)
    labels |> :binary.bin_to_list() |> Enum.take(count)
  end
end
