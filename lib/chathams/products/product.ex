defmodule Chathams.Products.Product do
  @moduledoc false

  use Ecto.Schema
  import Ecto.Changeset

  @derive {
    Blank.Schema,
    fields: [
      name: [searchable: true],
      price: [label: "Price ($)"],
      category: [searchable: true],
      available: [label: "Available"]
    ],
    identity_field: nil,
    order_field: nil
  }

  @type t :: %__MODULE__{
          id: integer() | nil,
          name: String.t() | nil,
          price: Decimal.t() | nil,
          category: String.t() | nil,
          available: boolean(),
          image_key: String.t() | nil,
          inserted_at: DateTime.t() | nil,
          updated_at: DateTime.t() | nil
        }

  schema "products" do
    field :name, :string
    field :price, :decimal
    field :category, :string
    field :available, :boolean, default: true
    # Set only through `Chathams.Products.put_image/3`, never cast from a form:
    # a key from a form could point at any stored file, such as a scan page.
    field :image_key, :string

    timestamps(type: :utc_datetime)
  end

  @doc false
  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(product, attrs) do
    product
    |> cast(attrs, [:name, :price, :category, :available])
    |> validate_required([:name, :price])
    |> validate_length(:name, max: 120)
    |> validate_length(:category, max: 60)
    |> validate_number(:price,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: Decimal.new("99999999.99")
    )
    |> validate_change(:price, fn :price, price ->
      if Decimal.equal?(Decimal.round(price, 2), price) do
        []
      else
        [price: "must have at most two decimal places"]
      end
    end)
  end
end
