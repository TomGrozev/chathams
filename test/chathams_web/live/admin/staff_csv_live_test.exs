defmodule ChathamsWeb.Admin.StaffCsvLiveTest do
  # Not async: the shared DB sandbox lets the LiveView process read and write
  # through the test's connection.
  use ChathamsWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Chathams.Accounts

  @path "/admin/staff-csv"

  setup %{conn: conn} do
    {:ok, conn, user} = log_in_admin(conn)
    {:ok, conn: conn, user: user}
  end

  describe "the staff CSV import page" do
    test "imports every row from the uploaded file", %{conn: conn} do
      csv = """
      sid,first_name,last_name,email
      CSV0001,Ada,Lovelace,ada@example.com
      CSV0002,Alan,Turing,alan@example.com
      """

      {:ok, view, _html} = live(conn, @path)

      view
      |> upload_csv("staff.csv", csv)
      |> form("#staff-csv-form")
      |> render_submit()

      assert render(view) =~ "Imported 2 staff members."
      assert Accounts.get_staff!("CSV0001").email == "ada@example.com"
      assert Accounts.get_staff!("CSV0002").first_name == "Alan"
    end

    test "shows a clear message for an empty file", %{conn: conn} do
      {:ok, view, _html} = live(conn, @path)

      view
      |> upload_csv("empty.csv", "\n")
      |> form("#staff-csv-form")
      |> render_submit()

      assert render(view) =~ "The file is empty or has only the header row."
      assert Accounts.list_staff() == []
    end

    test "lists every failed row with its line number and reason", %{conn: conn} do
      csv = """
      sid,first_name,last_name,email
      bad,Ada,Lovelace,ada@example.com
      CSV0001,Alan,Turing,alan@example.com
      CSV0002,,Turing,alan@example.com
      """

      {:ok, view, _html} = live(conn, @path)

      view
      |> upload_csv("staff.csv", csv)
      |> form("#staff-csv-form")
      |> render_submit()

      html = render(view)
      assert html =~ "Nothing was imported."
      assert has_element?(view, "#csv-error-2", "Line 2")
      assert has_element?(view, "#csv-error-4", "Line 4")
      assert has_element?(view, "#csv-error-4", "First name")
      assert has_element?(view, "#csv-error-4", "blank")
      assert Accounts.list_staff() == []
    end

    test "the staff list links to the CSV import page", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/admin/staff/")

      assert has_element?(view, "button", "Import from CSV")
      refute has_element?(view, "button", "Import staffs")
    end
  end

  defp upload_csv(view, name, content) do
    view
    |> file_input("#staff-csv-form", :csv, [%{name: name, content: content, type: "text/csv"}])
    |> render_upload(name)

    view
  end

  defp log_in_admin(conn) do
    email = "admin-#{System.unique_integer([:positive])}@example.com"

    {:ok, user} =
      Blank.Accounts.register_user(%{email: email, password: "Str0ng!Passw0rd"})

    {:ok, user} =
      user
      |> Ecto.Changeset.change(roles: [:system_admin])
      |> Chathams.Repo.update()

    token = Blank.Accounts.generate_user_session_token(user)

    conn = Plug.Test.init_test_session(conn, %{"user_token" => token})
    {:ok, conn, user}
  end
end
