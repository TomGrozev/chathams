defmodule ChathamsWeb.Admin.StaffLive do
  alias Chathams.Accounts.Staff

  use Blank.AdminPage,
    schema: Staff,
    icon: "hero-users",
    index_fields: [:sid, :full_name, :email, :deactivated_at, :not_in_directory],
    show_fields: [:sid, :full_name, :email, :not_in_directory, :inserted_at],
    edit_fields: [:sid, :first_name, :last_name, :email, :deactivated_at],
    index_buttons: [
      import: nil,
      directory: [
        icon: "hero-magnifying-glass",
        text: "Import from Directory",
        action: &__MODULE__.open_directory/1
      ],
      csv: [
        icon: "hero-arrow-up-tray",
        text: "Import from CSV",
        action: &__MODULE__.open_staff_csv/1
      ]
    ]

  @doc false
  @spec open_directory(Phoenix.LiveView.Socket.t()) :: {:noreply, Phoenix.LiveView.Socket.t()}
  def open_directory(socket) do
    {:noreply,
     Phoenix.LiveView.push_navigate(socket,
       to: Path.join(socket.assigns.path_prefix, "/directory")
     )}
  end

  @doc false
  @spec open_staff_csv(Phoenix.LiveView.Socket.t()) :: {:noreply, Phoenix.LiveView.Socket.t()}
  def open_staff_csv(socket) do
    {:noreply,
     Phoenix.LiveView.push_navigate(socket,
       to: Path.join(socket.assigns.path_prefix, "/staff-csv")
     )}
  end

  # Blank registers the generic import route for every admin page; staff has
  # its own CSV import, so send that URL there.
  @impl Blank.AdminPage
  def admin_hook(:handle_params, _params, %{assigns: %{live_action: :import}} = socket) do
    Phoenix.LiveView.push_navigate(socket,
      to: Path.join(socket.assigns.path_prefix, "/staff-csv")
    )
  end

  def admin_hook(_type, _params, socket), do: socket
end
