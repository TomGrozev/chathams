defmodule Chathams.Scan.LineReaderTest do
  use ExUnit.Case, async: true

  alias Chathams.Scan.LineReader

  @fixtures Path.expand("../../fixtures/line_reader", __DIR__)

  test "reads an amount crop restricted to digits and a decimal point" do
    result = LineReader.read(fixture("amount.png"), :amount)

    assert result.text == "9.0"
    assert result.agrees?
    assert result.score > 0.9
  end

  test "reads a sid character crop restricted to digits and capitals" do
    result = LineReader.read(fixture("sid.png"), :sid_char)

    assert result.text == "2"
    assert result.agrees?
    assert result.score > 0.9
  end

  test "reads a blank crop as empty with no score" do
    result = LineReader.read(fixture("blank.png"), :amount)

    assert result.text == ""
    assert result.score == nil
    assert result.agrees?
  end

  test "concurrent reads of different crops keep their own results" do
    crops = [{"amount.png", :amount, "9.0"}, {"sid.png", :sid_char, "2"}]

    tasks =
      for {name, kind, expected} <- crops, _ <- 1..4 do
        Task.async(fn ->
          png = fixture(name)

          for _ <- 1..3 do
            {expected, LineReader.read(png, kind)}
          end
        end)
      end

    for task <- tasks,
        {expected, result} <- Task.await(task, 120_000) do
      assert result.text == expected
      assert result.agrees?
      assert is_float(result.score)
      assert result.score > 0.9
    end
  end

  defp fixture(name), do: @fixtures |> Path.join(name) |> File.read!()
end
