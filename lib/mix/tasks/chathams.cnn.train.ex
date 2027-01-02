defmodule Mix.Tasks.Chathams.Cnn.Train do
  @shortdoc "Trains the scan reading CNN on EMNIST and writes the weights to priv/cnn"

  @moduledoc """
  Trains the two heads of the scan reading CNN on EMNIST and writes their
  weights into the app's private directory.

  The digit head trains on the EMNIST digits split. The alphanumeric head
  trains on the digits split and the letters split, with the letters mapped
  to classes 10 to 35, so its 36 classes are the ten digits then A to Z.

  The dataset is downloaded once into `_build/emnist` and is not committed.
  The weights it writes are committed.

      mix chathams.cnn.train
      mix chathams.cnn.train --epochs 5 --samples 60000
      mix chathams.cnn.train --heads digits

  ## Options

    * `--epochs` - passes over the training glyphs, default 3
    * `--samples` - training glyphs per split, default 30000
    * `--batch-size` - glyphs per training step, default 128
    * `--seed` - random seed, default 0
    * `--heads` - comma separated heads to train, default both
  """

  use Mix.Task

  alias Chathams.Scan.Cnn

  @url "https://biometrics.nist.gov/cs_links/EMNIST/gzip.zip"

  @members ~w(
    emnist-digits-train-images-idx3-ubyte.gz
    emnist-digits-train-labels-idx1-ubyte.gz
    emnist-digits-test-images-idx3-ubyte.gz
    emnist-digits-test-labels-idx1-ubyte.gz
    emnist-letters-train-images-idx3-ubyte.gz
    emnist-letters-train-labels-idx1-ubyte.gz
    emnist-letters-test-images-idx3-ubyte.gz
    emnist-letters-test-labels-idx1-ubyte.gz
  )

  @impl Mix.Task
  def run(args) do
    opts = options(args)

    Mix.Task.run("app.config")
    Application.ensure_all_started(:req)
    Application.ensure_all_started(:exla)

    data_dir = data_dir()
    ensure_dataset!(data_dir)

    Enum.each(opts.heads, fn head ->
      {train_images, train_labels, test_images, test_labels} = head_data(head, data_dir, opts)

      Mix.shell().info("Training #{head} on #{Nx.axis_size(train_images, 0)} glyphs ...")
      model_state = train(head, train_images, train_labels, opts)

      accuracy = evaluate(head, model_state, test_images, test_labels, opts)
      path = Cnn.weights_path(head)
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, Nx.serialize(model_state))

      Mix.shell().info(
        "#{head}: #{:erlang.float_to_binary(accuracy, decimals: 4)} EMNIST test accuracy " <>
          "(#{opts.epochs} epochs, #{Nx.axis_size(train_images, 0)} training glyphs)"
      )

      Mix.shell().info("Wrote #{path}")
    end)
  end

  defp options(args) do
    {opts, rest, invalid} =
      OptionParser.parse(args,
        strict: [
          epochs: :integer,
          samples: :integer,
          batch_size: :integer,
          seed: :integer,
          heads: :string
        ]
      )

    unless rest == [] and invalid == [] do
      Mix.raise("Unexpected arguments #{inspect(rest ++ invalid)}")
    end

    heads =
      opts
      |> Keyword.get(:heads, "digits,alphanumeric")
      |> String.split(",", trim: true)
      |> Enum.map(fn
        "digits" -> :digits
        "alphanumeric" -> :alphanumeric
        other -> Mix.raise("Unknown head #{inspect(other)}")
      end)

    %{
      heads: heads,
      epochs: Keyword.get(opts, :epochs, 3),
      samples: Keyword.get(opts, :samples, 30_000),
      batch_size: Keyword.get(opts, :batch_size, 128),
      seed: Keyword.get(opts, :seed, 0)
    }
  end

  defp data_dir, do: Path.join(Mix.Project.build_path(), "emnist")

  defp ensure_dataset!(dir) do
    File.mkdir_p!(dir)

    unless Enum.all?(@members, &File.exists?(Path.join(dir, &1))) do
      zip = Path.join(dir, "gzip.zip")

      unless File.exists?(zip), do: download!(zip)
      extract!(zip, dir)
    end
  end

  defp download!(zip) do
    Mix.shell().info("Downloading EMNIST to #{zip} ...")

    case Req.get(@url, into: File.stream!(zip, [:write]), receive_timeout: :infinity) do
      {:ok, %{status: 200}} -> :ok
      {:ok, %{status: status}} -> Mix.raise("EMNIST download failed with status #{status}")
      {:error, reason} -> Mix.raise("EMNIST download failed: #{inspect(reason)}")
    end
  end

  defp extract!(zip, dir) do
    Mix.shell().info("Extracting the digits and letters splits ...")

    names = Enum.map(@members, &~c"gzip/#{&1}")

    case :zip.extract(String.to_charlist(zip), [:memory, {:file_list, names}]) do
      {:ok, files} ->
        Enum.each(files, fn {name, data} ->
          File.write!(Path.join(dir, Path.basename(to_string(name))), data)
        end)

      {:error, reason} ->
        Mix.raise("Could not extract EMNIST: #{inspect(reason)}")
    end
  end

  defp head_data(:digits, dir, opts) do
    {digits_train_images, digits_train_labels} = split(dir, "digits", "train")
    {digits_test_images, digits_test_labels} = split(dir, "digits", "test")

    {train_images, train_labels} =
      subsample(digits_train_images, digits_train_labels, opts.samples)

    {prepare(train_images), train_labels, prepare(digits_test_images), digits_test_labels}
  end

  defp head_data(:alphanumeric, dir, opts) do
    {digits_train_images, digits_train_labels} = split(dir, "digits", "train")
    {letters_train_images, letters_train_labels} = split(dir, "letters", "train")
    {digits_test_images, digits_test_labels} = split(dir, "digits", "test")
    {letters_test_images, letters_test_labels} = split(dir, "letters", "test")

    {digit_images, digit_labels} =
      subsample(digits_train_images, digits_train_labels, opts.samples)

    {letter_images, letter_labels} =
      subsample(letters_train_images, letters_train_labels, opts.samples)

    train_images = Nx.concatenate([prepare(digit_images), prepare(letter_images)])
    train_labels = Nx.concatenate([digit_labels, letter_class(letter_labels)])

    test_images = Nx.concatenate([prepare(digits_test_images), prepare(letters_test_images)])
    test_labels = Nx.concatenate([digits_test_labels, letter_class(letters_test_labels)])

    {train_images, train_labels, test_images, test_labels}
  end

  # EMNIST letters are labelled 1 to 26, so A is 10 after the ten digits.
  defp letter_class(labels), do: Nx.add(labels, 9)

  defp split(dir, split, use) do
    images = read_idx3(Path.join(dir, "emnist-#{split}-#{use}-images-idx3-ubyte.gz"))
    labels = read_idx1(Path.join(dir, "emnist-#{split}-#{use}-labels-idx1-ubyte.gz"))
    {images, labels}
  end

  defp read_idx3(path) do
    <<0, 0, 8, 3, count::32, rows::32, columns::32, pixels::binary>> =
      path |> File.read!() |> :zlib.gunzip()

    # EMNIST stores every glyph transposed, so the raw rows and columns are
    # swapped relative to the glyph as it was written.
    Nx.from_binary(pixels, :u8)
    |> Nx.reshape({count, rows, columns})
    |> Nx.transpose(axes: [0, 2, 1])
  end

  defp read_idx1(path) do
    <<0, 0, 8, 1, count::32, labels::binary>> = path |> File.read!() |> :zlib.gunzip()
    Nx.from_binary(binary_part(labels, 0, count), :u8)
  end

  defp subsample(images, labels, count) do
    total = Nx.axis_size(images, 0)

    if count >= total do
      {images, labels}
    else
      index = Nx.tensor(Enum.take_random(0..(total - 1), count), type: :s64)
      {Nx.take(images, index), Nx.take(labels, index)}
    end
  end

  defp prepare(images) do
    images
    |> Nx.to_batched(1)
    |> Stream.map(fn one -> Cnn.preprocess(Nx.squeeze(one, axes: [0])) end)
    |> Enum.to_list()
    |> Nx.stack()
  end

  defp train(head, images, labels, opts) do
    classes = length(Cnn.classes(head))

    head
    |> Cnn.model()
    |> Axon.Loop.trainer(
      :categorical_cross_entropy,
      Polaris.Optimizers.adam(learning_rate: 0.001),
      seed: opts.seed,
      log: 0
    )
    |> Axon.Loop.metric(:accuracy)
    |> Axon.Loop.run(batches(images, labels, classes, opts), %{},
      epochs: opts.epochs,
      compiler: EXLA
    )
  end

  # A fresh shuffle on every pass over the data, so each epoch sees a new order.
  defp batches(images, labels, classes, opts) do
    total = Nx.axis_size(images, 0)
    :rand.seed(:exsss, {opts.seed, opts.seed + 1, opts.seed + 2})

    Stream.resource(
      # The last partial batch is dropped: EXLA compiles one function per batch
      # shape, so a short chunk would need a second compilation mid-epoch.
      fn ->
        Enum.chunk_every(Enum.shuffle(0..(total - 1)), opts.batch_size, opts.batch_size, :discard)
      end,
      fn
        [] ->
          {:halt, []}

        [chunk | rest] ->
          index = Nx.tensor(chunk, type: :s64)
          {[{Nx.take(images, index), one_hot(Nx.take(labels, index), classes)}], rest}
      end,
      fn _ -> :ok end
    )
  end

  defp one_hot(labels, classes) do
    labels
    |> Nx.new_axis(-1)
    |> Nx.equal(Nx.iota({classes}, type: :u8))
    |> Nx.as_type(:f32)
  end

  defp evaluate(head, model_state, images, labels, opts) do
    {_init, predict} = Axon.build(Cnn.model(head), compiler: EXLA, mode: :inference)
    total = Nx.axis_size(images, 0)

    # Slice by hand so the last short batch counts its glyphs once each:
    # `Nx.to_batched/3` repeats the first glyphs to fill a partial batch.
    correct =
      Enum.reduce(0..div(total - 1, opts.batch_size), 0, fn batch, correct ->
        start = batch * opts.batch_size
        count = min(opts.batch_size, total - start)
        batch_images = Nx.take(images, Nx.iota({count}, type: :s64) |> Nx.add(start))
        batch_labels = Nx.slice(labels, [start], [count])

        predicted = predict.(model_state, batch_images) |> Nx.argmax(axis: 1)
        correct + Nx.to_number(Nx.sum(Nx.equal(predicted, batch_labels)))
      end)

    correct / total
  end
end
