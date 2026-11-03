defmodule Chathams.ProductsFixtures do
  @moduledoc """
  This module defines test helpers for creating entities via the
  `Chathams.Products` context.
  """

  @doc """
  Generate a product with a unique name.
  """
  @spec product_fixture(map()) :: Chathams.Products.Product.t()
  def product_fixture(attrs \\ %{}) do
    {:ok, product} =
      attrs
      |> Enum.into(%{
        name: "product #{System.unique_integer([:positive])}",
        price: "2.50",
        category: "snacks"
      })
      |> Chathams.Products.create_product()

    product
  end
end
