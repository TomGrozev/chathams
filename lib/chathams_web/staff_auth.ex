defmodule ChathamsWeb.StaffAuth do
  @moduledoc """
  LiveView `on_mount` hooks for who may see what once signed in.

  Each hook runs after Blank has signed the person in, so `current_user` is
  set.

    * `:staff` lets a person in when their identity matches a staff sid, and
      assigns `current_staff`. Anyone else goes to the not-staff page.
    * `:not_staff` keeps staff off the not-staff page.
    * `:admin_home` sends Blank's dashboard to this app's admin home.
  """

  import Phoenix.Component, only: [assign: 2]
  import Phoenix.LiveView, only: [redirect: 2]

  alias Blank.Accounts.User
  alias Chathams.Accounts
  alias Chathams.Reminders

  # The key of the AD FS provider in `config :ueberauth, Ueberauth` (see
  # config/runtime.exs). Blank stores it as the user's `provider`.
  @adfs_provider "adfs"

  @doc false
  @spec on_mount(atom(), map(), map(), Phoenix.LiveView.Socket.t()) ::
          {:cont | :halt, Phoenix.LiveView.Socket.t()}
  def on_mount(:staff, _params, _session, socket) do
    case staff_for(socket.assigns.current_user) do
      nil ->
        {:halt, redirect(socket, to: "/not-staff")}

      staff ->
        {:cont, assign(socket, current_staff: staff, reminder: Reminders.current(staff))}
    end
  end

  def on_mount(:not_staff, _params, _session, socket) do
    case staff_for(socket.assigns.current_user) do
      nil -> {:cont, socket}
      _staff -> {:halt, redirect(socket, to: "/")}
    end
  end

  def on_mount(:admin_home, _params, _session, socket) do
    # Blank fixes its dashboard at the admin root and offers no hook for app
    # content, so send the landing page to ours. This hook runs for every
    # route in the admin session; only Blank's own dashboard is redirected.
    if socket.view == Blank.Pages.HomeLive do
      {:halt, redirect(socket, to: Path.join(socket.router.__blank_prefix__(), "/home"))}
    else
      {:cont, socket}
    end
  end

  defp staff_for(user), do: user |> identity() |> Accounts.get_staff_by_identity()

  # Blank stores the configured AD FS claim as `external_id`. A local password
  # user has no identity.
  defp identity(%User{provider: @adfs_provider, external_id: external_id}), do: external_id
  defp identity(%User{}), do: nil
end
