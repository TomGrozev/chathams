defmodule ChathamsWeb.Admin.SettingsLiveTest do
  # Not async: the shared DB sandbox lets the LiveView process read and write
  # through the same connection as the test.
  use ChathamsWeb.ConnCase, async: false

  import Chathams.AccountsFixtures
  import Phoenix.LiveViewTest

  alias Blank.Audit
  alias Chathams.Settings

  @edit_path "/admin/settings/chathams/1/edit"

  setup %{conn: conn} do
    {:ok, conn, user} = log_in_admin(conn)
    {:ok, conn: conn, user: user}
  end

  describe "the settings page" do
    test "renders every setting", %{conn: conn} do
      {:ok, view, _html} = live(conn, @edit_path)

      assert has_element?(view, "#settings-form")
      assert has_element?(view, "#settings-form_review_threshold")
      assert has_element?(view, "#settings-form_duplicate_match_share")
      assert has_element?(view, "#settings-form_scan_retention_days")
      assert has_element?(view, "#settings-form_reminder_weekday")
      assert has_element?(view, "#settings-form_reminders_enabled")
      assert has_element?(view, "#settings-form_reminder_text_firm")
      assert has_element?(view, "#settings-form_bank_details")
      assert has_element?(view, "#settings-form_email_sender")
      assert has_element?(view, "#settings-form_not_staff_text")
      assert has_element?(view, "#settings-form_sheet_title")
      assert has_element?(view, "#settings-form_sheet_portal_address")
    end

    test "saving a setting changes what Settings.get returns", %{conn: conn} do
      {:ok, view, _html} = live(conn, @edit_path)

      view
      |> form("#settings-form", item_params: %{review_threshold: "0.75"})
      |> render_submit()

      assert Settings.get(:review_threshold) == 0.75
    end

    test "rejects an invalid value and keeps the old one", %{conn: conn} do
      {:ok, view, _html} = live(conn, @edit_path)

      view
      |> form("#settings-form", item_params: %{review_threshold: "1.5"})
      |> render_submit()

      assert has_element?(view, "p", ~r/must be less than or equal to/)
      assert Settings.get(:review_threshold) == 0.9
    end

    test "rejects a number above its bound and keeps the old one", %{conn: conn} do
      {:ok, view, _html} = live(conn, @edit_path)

      view
      |> form("#settings-form", item_params: %{reminder_interval_weeks: "53"})
      |> render_submit()

      assert has_element?(view, "p", ~r/must be less than or equal to 52/)
      assert Settings.get(:reminder_interval_weeks) == 2
    end

    test "saves other settings when a stored value is outside a bound", %{conn: conn} do
      Settings.ensure_exists!()

      Settings.get()
      |> Ecto.Changeset.change(scan_retention_days: 9999)
      |> Chathams.Repo.update!()

      {:ok, view, _html} = live(conn, @edit_path)

      view
      |> form("#settings-form", item_params: %{review_threshold: "0.75"})
      |> render_submit()

      assert Settings.get(:review_threshold) == 0.75
      assert Settings.get(:scan_retention_days) == 9999
    end

    test "edits bank details and reminder texts in textareas and keeps line breaks", %{
      conn: conn
    } do
      {:ok, view, _html} = live(conn, @edit_path)

      assert has_element?(view, "textarea#settings-form_bank_details")
      assert has_element?(view, "textarea#settings-form_reminder_text_normal")
      assert has_element?(view, "textarea#settings-form_reminder_text_firm")

      view
      |> form("#settings-form",
        item_params: %{bank_details: "Bank: Chathams\nAcct: 12-3456"}
      )
      |> render_submit()

      assert Settings.get(:bank_details) == "Bank: Chathams\nAcct: 12-3456"
    end

    test "shows the ledger sheet preview on the sheet text settings page", %{conn: conn} do
      {:ok, view, _html} = live(conn, @edit_path)

      assert has_element?(view, "#sheet-preview")
      assert has_element?(view, "#settings-sheet-preview")
      assert render(view) =~ "Chathams ledger"
    end

    test "the preview follows the text typed into the form", %{conn: conn} do
      {:ok, view, _html} = live(conn, @edit_path)

      view
      |> form("#settings-form", item_params: %{sheet_title: "Edited ledger"})
      |> render_change()

      assert has_element?(view, "#settings-sheet-preview", "Edited ledger")
    end

    test "the preview shows a staff page and a blank page", %{conn: conn} do
      for n <- 1..9 do
        staff_fixture(%{first_name: "First#{n}", last_name: "Last#{n}", sid: "PRV000#{n}"})
      end

      {:ok, view, _html} = live(conn, @edit_path)
      page = "#settings-sheet-preview [data-page]"

      assert has_element?(view, "#{page}:nth-of-type(1) [data-kind=qr_code][data-row='8']")
      assert has_element?(view, "#{page}:nth-of-type(2) [data-kind=sid_cell][data-row='1']")
      refute has_element?(view, "#{page}:nth-of-type(2) [data-kind=qr_code]")
      refute has_element?(view, "#{page}:nth-of-type(3)")
    end

    test "the single settings row cannot be deleted from the index", %{conn: conn} do
      Settings.ensure_exists!()
      {:ok, view, _html} = live(conn, "/admin/settings/chathams")
      render_async(view)

      refute has_element?(view, "#items-1 a[data-confirm]")

      render_click(view, "delete", %{"id" => "1"})

      assert %{id: 1} = Chathams.Repo.get(Chathams.Settings.Setting, 1)
      assert Settings.get(:sheet_title) == "Chathams ledger"
    end

    test "each saved change writes a Blank audit log entry", %{conn: conn, user: user} do
      {:ok, view, _html} = live(conn, @edit_path)

      view
      |> form("#settings-form", item_params: %{duplicate_match_share: "70"})
      |> render_submit()

      assert [log] = Audit.list_all(where: [action: "setting.update"])
      assert log.action == "setting.update"
      assert log.params == %{"item_id" => 1}
      assert log.actor_email == user.email
    end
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
