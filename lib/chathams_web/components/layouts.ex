defmodule ChathamsWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use ChathamsWeb, :html

  import ChathamsWeb.PortalComponents, only: [balance_text: 1, money: 1]

  # Embed all files in layouts/* within this module.
  # The default root.html.heex file contains the HTML
  # skeleton of your application, namely HTML headers
  # and other static content.
  embed_templates "layouts/*"

  @doc """
  Renders the staff portal layout: the Chathams mark, the portal pages and
  sign out. Admin pages use Blank's layout instead.

  ## Examples

      <Layouts.app flash={@flash} current={:history}>
        <h1>Content</h1>
      </Layouts.app>

  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :current, :atom,
    default: nil,
    values: [nil, :balance, :history, :statement, :claims, :prices],
    doc: "the portal page shown; nil hides the portal pages, as on the not-staff page"

  attr :reminder, :map,
    default: nil,
    doc: "the banner content from `Chathams.Reminders.current/1`, nil when there is none"

  slot :inner_block, required: true

  @spec app(map()) :: Phoenix.LiveView.Rendered.t()
  def app(assigns) do
    ~H"""
    <div class="pt">
      <header class="pt-header">
        <div class="pt-wrap">
          <span class="pt-mark">Chathams</span>
          <nav :if={@current} class="pt-nav" aria-label="Your account">
            <.link
              :for={{page, label, path} <- portal_pages()}
              id={"nav-#{page}"}
              navigate={path}
              aria-current={page == @current && "page"}
            >
              {label}
            </.link>
          </nav>
          <.link id="sign-out" href="/auth/log_out" method="delete" class="pt-signout">
            Sign out
          </.link>
        </div>
      </header>

      <main class="pt-wrap pt-main">
        <section
          :if={@reminder}
          id="reminder-banner"
          class="pt-reminder"
          data-level={@reminder.level}
          role="status"
        >
          <p id="reminder-text" class="pt-reminder-text pt-linebreaks">{@reminder.text}</p>
          <p class="pt-small">
            Balance {balance_text(@reminder.balance)}, reminder limit {money(@reminder.limit)}.
          </p>
          <p class="pt-small pt-linebreaks">{@reminder.bank_details}</p>
          <.link id="reminder-claim-link" navigate={~p"/claims"} class="pt-link">
            Claim a bank transfer
          </.link>
        </section>

        {render_slot(@inner_block)}
      </main>

      <.flash_group flash={@flash} />
    </div>
    """
  end

  defp portal_pages do
    [
      {:balance, "Balance", ~p"/"},
      {:history, "History", ~p"/history"},
      {:statement, "Statement", ~p"/statement"},
      {:claims, "Claims", ~p"/claims"},
      {:prices, "Price list", ~p"/prices"}
    ]
  end

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  @spec flash_group(map()) :: Phoenix.LiveView.Rendered.t()
  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title={gettext("We can't find the internet")}
        phx-disconnected={show(".phx-client-error #client-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title={gettext("Something went wrong!")}
        phx-disconnected={show(".phx-server-error #server-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end

  @doc """
  Provides dark vs light theme toggle based on themes defined in app.css.

  See <head> in root.html.heex which applies the theme before page load.
  """
  @spec theme_toggle(map()) :: Phoenix.LiveView.Rendered.t()
  def theme_toggle(assigns) do
    ~H"""
    <div class="card relative flex flex-row items-center border-2 border-base-300 bg-base-300 rounded-full">
      <div class="absolute w-1/3 h-full rounded-full border-1 border-base-200 bg-base-100 brightness-200 left-0 [[data-theme=light]_&]:left-1/3 [[data-theme=dark]_&]:left-2/3 transition-[left]" />

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="system"
      >
        <.icon name="hero-computer-desktop-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="light"
      >
        <.icon name="hero-sun-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="dark"
      >
        <.icon name="hero-moon-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>
    </div>
    """
  end
end
