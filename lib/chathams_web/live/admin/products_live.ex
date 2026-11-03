defmodule ChathamsWeb.Admin.ProductsLive do
  @moduledoc """
  The products admin page.

  Blank saves a `product.update` entry for every change but keeps only the item
  id in it. This page adds an `app.product_price_changed` entry carrying the old
  and new price when a saved edit changes the price, so the audit log is a
  readable price history.
  """

  alias Blank.Audit
  alias Chathams.Products
  alias Chathams.Products.Product

  use Blank.AdminPage,
    schema: Product,
    icon: "hero-shopping-bag",
    index_fields: [:name, :price, :category, :available],
    show_fields: [:name, :price, :category, :available, :inserted_at, :updated_at],
    edit_fields: [:name, :price, :category, :available],
    index_buttons: [
      import: nil,
      print: [
        icon: "hero-printer",
        text: "Print poster",
        action: :navigate,
        path: "/admin/poster"
      ]
    ]

  defoverridable handle_event: 3

  @impl Phoenix.LiveView
  def handle_event("save", %{"item_params" => attrs} = params, socket) do
    changeset = Products.change_product(socket.assigns.item, attrs)
    result = Blank.AdminPage.handle_event("save", params, socket)
    log_price_change(socket, changeset)
    result
  end

  def handle_event(event, params, socket) do
    Blank.AdminPage.handle_event(event, params, socket)
  end

  defp log_price_change(
         %{
           assigns: %{
             live_action: :edit,
             item: %Product{id: id, price: old_price},
             audit_context: audit_context
           }
         },
         changeset
       )
       when not is_nil(old_price) do
    new_price = Ecto.Changeset.get_change(changeset, :price)

    if changeset.valid? and match?(%Decimal{}, new_price) and
         not Decimal.equal?(old_price, new_price) do
      Audit.log!(audit_context, "app.product_price_changed", %{
        product_id: id,
        old_price: Decimal.to_string(old_price),
        new_price: Decimal.to_string(new_price)
      })
    end

    :ok
  end

  defp log_price_change(_socket, _changeset), do: :ok
end
