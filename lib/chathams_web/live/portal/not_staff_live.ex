defmodule ChathamsWeb.Portal.NotStaffLive do
  @moduledoc """
  The page for a signed-in person whose identity matches no staff sid. Its
  message is the `not_staff_text` setting, so admins can say who to ask.
  """
  use ChathamsWeb, :live_view

  alias Chathams.Settings

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <section id="not-staff" class="pt-card pt-notice pt-rise">
        <h1 class="pt-notice-text">{@message}</h1>
        <p class="pt-small">You are signed in as {@current_user.email}.</p>
      </section>
    </Layouts.app>
    """
  end

  @impl Phoenix.LiveView
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "Not set up as staff",
       message: Settings.get(:not_staff_text)
     )}
  end
end
