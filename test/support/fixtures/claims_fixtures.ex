defmodule Chathams.ClaimsFixtures do
  @moduledoc """
  Test helpers for payment claims.
  """

  alias Chathams.Claims

  @doc """
  Creates a pending claim for `staff`.
  """
  @spec claim_fixture(Chathams.Accounts.Staff.t(), map()) :: Chathams.Claims.PaymentClaim.t()
  def claim_fixture(staff, attrs \\ %{}) do
    {:ok, claim} =
      attrs
      |> Enum.into(%{amount: "10.00", paid_on: ~D[2026-11-01]})
      |> then(&Claims.create_claim(staff, &1))

    claim
  end
end
