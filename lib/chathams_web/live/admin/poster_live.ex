defmodule ChathamsWeb.Admin.PosterLive do
  @moduledoc """
  The price poster: an A4 portrait print view of the current price list.

  The page skips Blank's admin layout so the browser prints only the poster.
  """

  use ChathamsWeb, :live_view
  use Blank.Authorization, :product

  alias Chathams.Clock
  alias Chathams.Money
  alias Chathams.Products

  @print_date_format "%-d %B %Y"

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <style>
      @page {
        size: A4 portrait;
        margin: 12mm;
      }

      .poster {
        width: 186mm;
        min-height: 273mm;
        margin: 0 auto;
        padding: 0;
        color: #111;
        background: #fff;
        font-family: Georgia, "Times New Roman", serif;
      }

      .poster-header {
        border-bottom: 1mm solid #111;
        padding-bottom: 4mm;
        margin-bottom: 6mm;
      }

      .poster-title {
        margin: 0;
        font-size: 14mm;
        line-height: 1.1;
      }

      .poster-date {
        margin: 2mm 0 0;
        font-size: 5mm;
      }

      .poster-group {
        margin-bottom: 7mm;
      }

      .poster-group-title {
        margin: 0 0 2mm;
        font-size: 7mm;
        line-height: 1.2;
        text-transform: uppercase;
        letter-spacing: 0.4mm;
      }

      .poster-items {
        margin: 0;
        padding: 0;
        list-style: none;
      }

      .poster-item {
        display: flex;
        justify-content: space-between;
        gap: 6mm;
        padding: 1.5mm 0;
        border-bottom: 0.2mm solid #bbb;
        font-size: 6mm;
        line-height: 1.3;
      }

      .poster-price {
        font-variant-numeric: tabular-nums;
        white-space: nowrap;
      }
    </style>

    <main class="poster" id="price-poster">
      <header class="poster-header">
        <h1 class="poster-title">Price list</h1>
        <p class="poster-date" id="poster-date">Prices as of {@print_date}</p>
      </header>

      <section
        :for={{{category, products}, index} <- Enum.with_index(@groups)}
        id={"poster-group-#{index}"}
        class="poster-group"
      >
        <h2 class="poster-group-title">{category}</h2>
        <ul class="poster-items">
          <li
            :for={product <- products}
            id={"poster-product-#{product.id}"}
            class="poster-item"
          >
            <span class="poster-product-name">{product.name}</span>
            <span class="poster-price">{Money.format(product.price)}</span>
          </li>
        </ul>
      </section>
    </main>
    """
  end

  @impl Phoenix.LiveView
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       groups: Products.list_price_list(),
       print_date: Calendar.strftime(Clock.today(), @print_date_format)
     ), layout: false}
  end
end
