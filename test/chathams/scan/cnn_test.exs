defmodule Chathams.Scan.CnnTest do
  use ExUnit.Case, async: true

  alias Chathams.EmnistFixtures
  alias Chathams.Scan.Cnn

  describe "classes/1" do
    test "the digit head has ten classes in digit order" do
      assert Cnn.classes(:digits) == ~w(0 1 2 3 4 5 6 7 8 9)
    end

    test "the alphanumeric head is the ten digits then the capital letters" do
      classes = Cnn.classes(:alphanumeric)

      assert length(classes) == 36
      assert Enum.take(classes, 10) == ~w(0 1 2 3 4 5 6 7 8 9)
      assert Enum.at(classes, 10) == "A"
      assert Enum.at(classes, 35) == "Z"
    end
  end

  describe "preprocess/1" do
    test "scales the longest side of the ink to 20 px and centres it in 28 x 28" do
      wide = Nx.broadcast(Nx.tensor(255, type: :u8), {10, 40})

      prepared = Cnn.preprocess(wide)

      assert Nx.shape(prepared) == {28, 28, 1}
      assert ink_bounds(prepared) == {11, 15, 4, 23}
    end

    test "keeps white ink on a black ground, scaled to the unit interval" do
      square = Nx.broadcast(Nx.tensor(255, type: :u8), {20, 20})

      prepared = Cnn.preprocess(square)

      assert ink_bounds(prepared) == {4, 23, 4, 23}
      assert Nx.to_number(Nx.reduce_max(prepared)) == 1.0
      assert Nx.to_number(Nx.reduce_min(prepared)) == 0.0
    end

    test "a blank glyph stays blank" do
      prepared = Cnn.preprocess(Nx.broadcast(Nx.tensor(0, type: :u8), {28, 28}))

      assert Nx.shape(prepared) == {28, 28, 1}
      assert Nx.to_number(Nx.sum(prepared)) == 0.0
    end
  end

  describe "probabilities/2" do
    test "reads a known EMNIST digit" do
      {_label, image} = glyph(:digits, 0)

      probabilities = Cnn.probabilities(:digits, Nx.stack([Cnn.preprocess(image)]))

      assert Nx.shape(probabilities) == {1, 10}
      assert predicted_class(probabilities) == 0
      assert_close(Nx.sum(probabilities, axes: [1]), Nx.tensor([1.0]), atol: 1.0e-5)
    end

    test "reads a known EMNIST letter as the alphanumeric head's A" do
      {_label, image} = glyph(:letters, 1)

      probabilities = Cnn.probabilities(:alphanumeric, Nx.stack([Cnn.preprocess(image)]))

      assert Nx.shape(probabilities) == {1, 36}
      class = probabilities |> predicted_class() |> then(&Enum.at(Cnn.classes(:alphanumeric), &1))
      assert class == "A"
    end

    test "returns one row per glyph in a single batched call" do
      inputs =
        for {_label, image} <- Enum.take(EmnistFixtures.glyphs(:digits), 3),
            do: Cnn.preprocess(image)

      batch = Nx.stack(inputs)

      probabilities = Cnn.probabilities(:digits, batch)

      assert Nx.shape(probabilities) == {3, 10}
      assert_close(Nx.sum(probabilities, axes: [1]), Nx.tensor([1.0, 1.0, 1.0]), atol: 1.0e-5)

      per_glyph =
        inputs
        |> Enum.map(&Cnn.probabilities(:digits, Nx.new_axis(&1, 0)))
        |> Nx.concatenate(axis: 0)

      assert_close(probabilities, per_glyph, atol: 1.0e-5)
    end
  end

  describe "model/1 and the committed weights" do
    test "both heads have committed weights in the app's private directory" do
      priv = Path.expand(:code.priv_dir(:chathams))

      for head <- [:digits, :alphanumeric] do
        path = Cnn.weights_path(head)
        assert File.exists?(path), "missing weights for #{head} at #{path}"
        assert String.starts_with?(Path.expand(path), priv)
      end
    end

    test "inference uses the model definition that trained, not a copy" do
      {_label, image} = glyph(:digits, 0)
      input = Nx.stack([Cnn.preprocess(image)])

      {_init, predict} = Axon.build(Cnn.model(:digits), compiler: EXLA)

      model_state =
        Cnn.weights_path(:digits) |> File.read!() |> Nx.deserialize() |> Axon.ModelState.new()

      assert_close(Cnn.probabilities(:digits, input), predict.(model_state, input), atol: 1.0e-5)
    end
  end

  defp glyph(head, label) do
    Enum.find(EmnistFixtures.glyphs(head), fn {fixture_label, _image} ->
      fixture_label == label
    end)
  end

  defp predicted_class(probabilities) do
    probabilities |> Nx.argmax(axis: 1) |> Nx.to_flat_list() |> hd()
  end

  defp assert_close(left, right, opts) do
    atol = Keyword.fetch!(opts, :atol)

    assert Nx.to_number(Nx.all_close(left, right, atol: atol)) == 1,
           "expected #{inspect(Nx.to_flat_list(left))} to be close to #{inspect(Nx.to_flat_list(right))}"
  end

  defp ink_bounds(tensor) do
    {_height, width, _channels} = Nx.shape(tensor)
    pixels = tensor |> Nx.squeeze(axes: [2]) |> Nx.to_flat_list()

    coordinates =
      for {value, index} <- Enum.with_index(pixels), value > 0 do
        {div(index, width), rem(index, width)}
      end

    {rows, columns} = Enum.unzip(coordinates)

    {Enum.min(rows), Enum.max(rows), Enum.min(columns), Enum.max(columns)}
  end
end
