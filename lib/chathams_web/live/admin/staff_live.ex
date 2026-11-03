defmodule ChathamsWeb.Admin.StaffLive do
  alias Chathams.Accounts.Staff

  use Blank.AdminPage,
    schema: Staff,
    icon: "hero-users",
    index_fields: [:sid, :full_name, :email, :deactivated_at],
    show_fields: [:sid, :full_name, :email, :deactivated_at, :not_in_directory, :inserted_at],
    edit_fields: [:sid, :first_name, :last_name, :email, :deactivated_at]
end
