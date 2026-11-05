defmodule Chathams.Money do
  @moduledoc """
  How the app writes money.

  An amount carries no sign in its text. A balance below zero is a credit and
  reads "Credit $2.00", never "-$2.00", so a credit never looks like a debt.
  The context owns these rules so the email, the printed poster and every page
  write the same digits.
  """

  @doc """
  Formats an amount as dollars with two places, without a sign.

  ## Examples

      iex> Chathams.Money.format(Decimal.new("2.5"))
      "$2.50"

      iex> Chathams.Money.format(Decimal.new("12"))
      "$12.00"
  """
  @spec format(Decimal.t()) :: String.t()
  def format(%Decimal{} = amount) do
    "$" <> (amount |> Decimal.abs() |> Decimal.round(2) |> Decimal.to_string(:normal))
  end

  @doc """
  Says an amount that may be a credit: "$4.20", "Credit $2.00" or "$0.00".
  """
  @spec balance(Decimal.t()) :: String.t()
  def balance(%Decimal{} = amount) do
    if credit?(amount), do: "Credit " <> format(amount), else: format(amount)
  end

  @doc """
  True when an amount is below zero.
  """
  @spec credit?(Decimal.t()) :: boolean()
  def credit?(%Decimal{} = amount), do: Decimal.compare(amount, 0) == :lt

  @doc """
  Says a difference with a direction. A cash count difference is not a credit:
  a shortfall reads "−$3.00".
  """
  @spec difference(Decimal.t()) :: String.t()
  def difference(%Decimal{} = amount) do
    if Decimal.negative?(amount), do: "−" <> format(amount), else: format(amount)
  end
end
