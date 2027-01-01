defmodule ChathamsWeb.Admin.StaffLive do
  alias Chathams.Accounts.Staff

  use Blank.AdminPage,
    schema: Staff,
    icon: "hero-users",
    index_fields: [:sid, :full_name, :email, :not_in_directory],
    show_fields: [:sid, :full_name, :email, :not_in_directory, :inserted_at],
    edit_fields: [:sid, :first_name, :last_name, :email, :deactivated_at],
    index_buttons: [
      directory: [
        icon: "hero-magnifying-glass",
        text: "Import from Directory",
        action: &__MODULE__.open_directory/1
      ]
    ]

  defoverridable handle_params: 3

  # Blank's edit action keeps an existing :form assign, so the previous staff
  # member's values stayed on the form when the next edit link was patched in.
  @impl Phoenix.LiveView
  def handle_params(params, url, socket) do
    super(params, url, %{socket | assigns: Map.delete(socket.assigns, :form)})
  end

  @doc false
  @spec open_directory(Phoenix.LiveView.Socket.t()) :: {:noreply, Phoenix.LiveView.Socket.t()}
  def open_directory(socket) do
    {:noreply,
     Phoenix.LiveView.push_navigate(socket,
       to: Path.join(socket.assigns.path_prefix, "/directory")
     )}
  end
end
