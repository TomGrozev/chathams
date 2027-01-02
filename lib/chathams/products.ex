defmodule Chathams.Products do
  @moduledoc """
  The Products context: the price list and its admin maintenance.

  Only the current price is stored. Blank's audit log is the price history:
  every create, price change and availability change writes an audit entry
  through `Blank.Context`, and a changed price also writes an
  `app.product_price_changed` entry with the old and new price.

  A product can have one photo for the staff price list. The photo is stored
  through `Chathams.Storage` as a JPEG under `products/<id>/`, and the product
  keeps only its storage key.
  """

  import Ecto.Query, warn: false

  alias Blank.Audit
  alias Blank.Audit.AuditLog
  alias Blank.Context, as: BlankContext
  alias Chathams.Products.Product
  alias Chathams.Repo
  alias Chathams.Storage

  # The longest edge of a stored photo, in pixels: sharp on a phone's price
  # list card at 2x, small enough to inline in the page as a data URI.
  @image_edge 720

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

  The group key is the category text. Products with no category share the
  `"Other"` group.
  """
  @spec list_price_list() :: [{String.t(), [Product.t()]}]
  def list_price_list do
    Product
    |> where([p], p.available)
    |> order_by([p], asc: fragment("COALESCE(?, 'Other')", p.category), asc: p.name)
    |> Repo.all()
    |> Enum.chunk_by(&group_name/1)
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
  the old and new price, so the log is readable as a price history. The update
  and that entry are written in one transaction, so one cannot exist without
  the other.
  """
  @spec update_product(Product.t(), map(), AuditLog.t()) ::
          {:ok, Product.t()} | {:error, Ecto.Changeset.t()}
  def update_product(%Product{} = product, attrs, audit_context \\ AuditLog.system()) do
    Repo.transaction(fn ->
      case BlankContext.update(Repo, audit_context, product, attrs) do
        {:ok, updated} ->
          log_price_change(product.price, updated, audit_context)
          updated

        {:error, changeset} ->
          Repo.rollback(changeset)
      end
    end)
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
  Stores a photo for a product, replacing any earlier one.

  `upload` is the uploaded file's bytes in any format libvips reads. The photo
  is turned upright, shrunk to fit #{@image_edge} pixels, flattened onto white
  and stored as a JPEG without its metadata, such as a phone's location.
  Bytes that are not an image return `{:error, :not_an_image}` and change
  nothing. The change writes an `app.product_image_changed` audit entry.
  """
  @spec put_image(Product.t(), binary(), AuditLog.t()) ::
          {:ok, Product.t()} | {:error, :not_an_image | term()}
  def put_image(%Product{} = product, upload, audit_context \\ AuditLog.system())
      when is_binary(upload) do
    key = image_key(product)

    with {:ok, jpeg} <- to_jpeg(upload),
         :ok <- Storage.put(key, jpeg),
         {:ok, updated} <- set_image_key(product, key, audit_context) do
      delete_image_file(product.image_key)
      {:ok, updated}
    end
  end

  @doc """
  Removes a product's photo, so the price list shows its plain tile.
  """
  @spec remove_image(Product.t(), AuditLog.t()) :: {:ok, Product.t()} | {:error, term()}
  def remove_image(product, audit_context \\ AuditLog.system())

  def remove_image(%Product{image_key: nil} = product, _audit_context), do: {:ok, product}

  def remove_image(%Product{image_key: key} = product, audit_context) do
    with {:ok, updated} <- set_image_key(product, nil, audit_context) do
      delete_image_file(key)
      {:ok, updated}
    end
  end

  @doc """
  Reads a product's stored photo as JPEG bytes.

  A product without a photo returns `{:error, :no_image}`.
  """
  @spec image(Product.t()) :: {:ok, binary()} | {:error, :no_image | :not_found | term()}
  def image(%Product{image_key: nil}), do: {:error, :no_image}
  def image(%Product{image_key: key}), do: Storage.get(key)

  # A fresh random name per photo, so a replaced photo never shares a key
  # with the one it replaces and deleting the old file cannot hit the new one.
  defp image_key(%Product{id: id}) do
    "products/#{id}/#{Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)}.jpg"
  end

  defp to_jpeg(upload) do
    with {:ok, image} <- Image.from_binary(upload),
         {:ok, {upright, _flags}} <- Image.autorotate(image),
         {:ok, small} <- Image.thumbnail(upright, @image_edge, resize: :down),
         {:ok, flat} <- Image.flatten(small, background_color: :white) do
      Image.write(flat, :memory, suffix: ".jpg", quality: 82, strip_metadata: true)
    else
      {:error, _reason} -> {:error, :not_an_image}
    end
  end

  defp set_image_key(product, key, audit_context) do
    with {:ok, updated} <- product |> Ecto.Changeset.change(image_key: key) |> Repo.update() do
      Audit.log!(audit_context, "app.product_image_changed", %{
        product_id: product.id,
        has_image: not is_nil(key)
      })

      {:ok, updated}
    end
  end

  # A leftover file is harmless, so a failed delete does not undo the change.
  defp delete_image_file(nil), do: :ok
  defp delete_image_file(key), do: Storage.delete(key)

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking product changes.
  """
  @spec change_product(Product.t(), map()) :: Ecto.Changeset.t()
  def change_product(%Product{} = product, attrs \\ %{}) do
    Product.changeset(product, attrs)
  end
end
