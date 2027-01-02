defmodule ChathamsWeb.Portal.PriceListLive do
  @moduledoc """
  The current price list for staff: a card for each available product, with
  its photo, name, price and category, in category order.
  """
  use ChathamsWeb, :live_view

  import ChathamsWeb.PortalComponents

  alias Chathams.Products

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current={:prices} reminder={@reminder}>
      <section class="pt-page-head pt-rise">
        <h1 class="pt-title">Price list</h1>
        <p class="pt-lede">Write the price in a box on your row of the sheet.</p>
      </section>

      <p :if={@products == []} id="no-products" class="pt-empty pt-rise">
        There are no products on the price list yet.
      </p>

      <ul :if={@products != []} id="price-list" class="pt-products">
        <li
          :for={{category, product} <- @products}
          id={"product-#{product.id}"}
          class="pt-product pt-rise"
        >
          <img
            :if={@photos[product.id]}
            src={@photos[product.id]}
            alt=""
            class="pt-product-photo"
          />
          <span :if={!@photos[product.id]} class="pt-product-photo is-empty" aria-hidden="true">
            {String.first(product.name)}
          </span>
          <span class="pt-product-text">
            <span class="pt-product-name">{product.name}</span>
            <span class="pt-product-price">{money(product.price)}</span>
            <span class="pt-product-category">{category}</span>
          </span>
        </li>
      </ul>
    </Layouts.app>
    """
  end

  @impl Phoenix.LiveView
  def mount(_params, _session, socket) do
    products =
      for {category, products} <- Products.list_price_list(), product <- products do
        {category, product}
      end

    {:ok,
     assign(socket,
       page_title: "Price list",
       products: products,
       photos: photos(products)
     )}
  end

  # ponytail: every photo is read from storage and inlined on each mount, like
  # the history page's box crops. Photos are shrunk on upload, so a price list
  # of a few dozen products stays a few megabytes; the upgrade is a photo
  # route the browser can cache.
  defp photos(products) do
    for {_category, product} <- products,
        {:ok, jpeg} <- [Products.image(product)],
        into: %{} do
      {product.id, "data:image/jpeg;base64," <> Base.encode64(jpeg)}
    end
  end
end
