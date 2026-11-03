defmodule Chathams.Products do
  @moduledoc """
  The Products context: the price list and its admin maintenance.

  Only the current price is stored. Blank's audit log is the price history:
  every create, price change and availability change writes an audit entry
  through `Blank.Context`, and a changed price also writes an
  `app.product_price_changed` entry with the old and new price.
  """

  import Ecto.Query, warn: false

  alias Blank.Audit
  alias Blank.Audit.AuditLog
  alias Blank.Context, as: BlankContext
  alias Chathams.Products.Product
  alias Chathams.Repo

  @doc """
  Returns the list of products, ordered by category, then name.

  Products with no category come last.
  """
  @spec list_products() :: [Product.t()]
  def list_products do
    Repo.all(
      from(p in Product,
        order_by: [asc_nulls_last: p.category, asc: p.name]
      )
    )
  end

  @doc """
  Returns the price list for the poster: available products only, grouped by
  category, then name.

  The group key is the category text. Products with no category are grouped
  under `"Other"`.
  """
  @spec list_price_list() :: [{String.t(), [Product.t()]}]
  def list_price_list do
    Product
    |> where([p], p.available)
    |> order_by([p], asc_nulls_last: p.category, asc: p.name)
    |> Repo.all()
    |> Enum.chunk_by(& &1.category)
    |> Enum.map(fn [first | _] = products -> {group_name(first), products} end)
  end

  defp group_name(%Product{category: nil}), do: "Other"
  defp group_name(%Product{category: category}), do: category

  @doc """
  Gets a single product.

  Raises `Ecto.NoResultsError` if the product does not exist.
  """
  @spec get_product!(integer()) :: Product.t()
  def get_product!(id), do: Repo.get!(Product, id)

  @doc """
  Creates a product.

  Pass an audit context to record who made the change. The default is a system
  log, for writes with no signed-in admin, such as seeds.
  """
  @spec create_product(map(), AuditLog.t()) ::
          {:ok, Product.t()} | {:error, Ecto.Changeset.t()}
  def create_product(attrs, audit_context \\ AuditLog.system()) do
    BlankContext.create(Repo, audit_context, %Product{}, attrs)
  end

  @doc """
  Updates a product, usually its price or available flag.

  A changed price also writes an `app.product_price_changed` audit entry with
  the old and new price, so the log is readable as a price history.
  """
  @spec update_product(Product.t(), map(), AuditLog.t()) ::
          {:ok, Product.t()} | {:error, Ecto.Changeset.t()}
  def update_product(%Product{} = product, attrs, audit_context \\ AuditLog.system()) do
    case BlankContext.update(Repo, audit_context, product, attrs) do
      {:ok, updated} ->
        log_price_change(product.price, updated, audit_context)
        {:ok, updated}

      error ->
        error
    end
  end

  defp log_price_change(nil, _updated, _audit_context), do: :ok

  defp log_price_change(old_price, %Product{price: new_price} = product, audit_context) do
    if Decimal.equal?(old_price, new_price) do
      :ok
    else
      Audit.log!(audit_context, "app.product_price_changed", %{
        product_id: product.id,
        old_price: Decimal.to_string(old_price),
        new_price: Decimal.to_string(new_price)
      })
    end
  end

  @doc """
  Deletes a product.
  """
  @spec delete_product(Product.t(), AuditLog.t()) ::
          {:ok, Product.t()} | {:error, Ecto.Changeset.t()}
  def delete_product(%Product{} = product, audit_context \\ AuditLog.system()) do
    BlankContext.delete(Repo, audit_context, product)
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking product changes.
  """
  @spec change_product(Product.t(), map()) :: Ecto.Changeset.t()
  def change_product(%Product{} = product, attrs \\ %{}) do
    Product.changeset(product, attrs)
  end
end
