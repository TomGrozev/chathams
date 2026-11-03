defmodule ChathamsWeb.Admin.StaffLive do
  alias Chathams.Accounts.Staff

  use Blank.AdminPage,
    schema: Staff,
    icon: "hero-users",
    index_fields: [:sid, :full_name, :email, :not_in_directory, :deactivated_at],
    show_fields: [:sid, :full_name, :email, :not_in_directory, :inserted_at],
    edit_fields: [:sid, :first_name, :last_name, :email, :deactivated_at],
    index_buttons: [
      directory: [
        icon: "hero-magnifying-glass",
        text: "Import from Directory",
        action: &__MODULE__.open_directory/1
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
end
