defmodule ChathamsWeb.PortalLiveTest do
  # Not async: the Directory test adapter is a named process and the LiveView
  # shares the test's DB sandbox connection.
  use ChathamsWeb.ConnCase, async: false

  use Oban.Testing, repo: Chathams.Repo

  import Phoenix.LiveViewTest
  import Chathams.AccountsFixtures
  import Chathams.LedgerFixtures
  import Chathams.ProductsFixtures

  alias Chathams.Claims
  alias Chathams.Ledger
  alias Chathams.Products
  alias Chathams.Reminders.Email
  alias Chathams.Settings

  setup do
    start_supervised!(Chathams.Directory.InMemory)
    :ok
  end

  describe "signing in" do
    test "a person who is not signed in is sent to the sign-in page", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/auth/log_in"}}} = live(conn, ~p"/")
    end

    test "a signed-in person whose identity matches no sid sees the not-staff page", %{
      conn: conn
    } do
      staff_fixture(%{sid: "ABC1234"})
      conn = log_in(conn, identity: "XYZ9999")

      assert {:error, {:redirect, %{to: "/not-staff"}}} = live(conn, ~p"/")

      {:ok, view, _html} = live(conn, ~p"/not-staff")
      assert has_element?(view, "#not-staff", "You are not set up as staff. Ask an admin.")
    end

    test "the not-staff page says the not-staff text setting", %{conn: conn} do
      Settings.ensure_exists!()
      |> Ecto.Changeset.change(not_staff_text: "Ask Mere in payroll.")
      |> Chathams.Repo.update!()

      conn = log_in(conn, identity: "nobody")
      {:ok, view, _html} = live(conn, ~p"/not-staff")

      assert has_element?(view, "#not-staff h1", "Ask Mere in payroll.")
      refute has_element?(view, "#not-staff", "You are not set up as staff")
      assert has_element?(view, "#not-staff", "You are signed in as")
    end

    test "an admin with a local password and no identity is not staff", %{conn: conn} do
      conn = log_in(conn, identity: nil, roles: [:system_admin])

      assert {:error, {:redirect, %{to: "/not-staff"}}} = live(conn, ~p"/history")
    end

    test "staff on the not-staff page go to their balance", %{conn: conn} do
      staff = staff_fixture()
      conn = log_in(conn, identity: staff.sid)

      assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/not-staff")
    end
  end

  describe "balance" do
    test "leads with the balance under a plain label and sums the latest collection", %{
      conn: conn
    } do
      staff = staff_fixture(%{first_name: "Ada"})
      posted_scan(staff, "12.40", %{collected_on: ~D[2026-11-01]})

      {:ok, view, html} = live(log_in(conn, identity: String.downcase(staff.sid)), ~p"/")

      assert has_element?(view, "#balance-label", "Your balance")
      assert has_element?(view, "#balance", "$12.40")
      refute html =~ ~r/\bowe\b/i
      assert has_element?(view, "#latest-collection", "1 purchase")
      assert has_element?(view, "#latest-collection [data-role=bought]", "$12.40")
      refute has_element?(view, "#latest-collection [data-role=paid]")
      assert has_element?(view, "#latest-collection [data-role=closing]", "$12.40")
    end

    test "shows a credit as a credit, not a negative amount", %{conn: conn} do
      staff = staff_fixture()

      {:ok, _payment} =
        Ledger.record_payment(%{
          staff_sid: staff.sid,
          amount: "2.00",
          method: "bank_transfer",
          received_on: ~D[2026-11-02]
        })

      {:ok, view, html} = live(log_in(conn, identity: staff.sid), ~p"/")

      assert has_element?(view, "#balance-label", "Your balance")
      assert has_element?(view, "#balance", "Credit $2.00")
      refute html =~ "-$2.00"
    end

    test "writes the reminder email's money the same way the balance page does", %{conn: conn} do
      staff = staff_fixture(%{first_name: "Ada", email: "ada@example.com"})
      posted_scan(staff, "12.4", %{collected_on: ~D[2026-11-01]})
      balance = Ledger.balance(staff)

      email =
        Email.reminder(%{
          staff: staff,
          level: :normal,
          text: "Your Chathams balance is above the reminder limit.",
          balance: balance,
          last_collection_total: balance,
          claims: [],
          bank_details: "Pay by bank transfer.",
          portal_url: "http://localhost/"
        })

      {:ok, view, _html} = live(log_in(conn, identity: staff.sid), ~p"/")

      assert email.text_body =~ "Balance: $12.40"
      assert has_element?(view, "#balance", "$12.40")
    end
  end

  describe "history" do
    test "shows each collection's purchases with their box crops, payments and closing balance",
         %{conn: conn} do
      staff = staff_fixture()
      {_scan, purchase, cash} = posted_scan_with_cash(staff, "10.00", "4.00")

      {:ok, view, html} = live(log_in(conn, identity: staff.sid), ~p"/history")

      assert has_element?(view, "#collection-2026-11-01")
      assert has_element?(view, "#purchase-#{purchase.id}", "$10.00")
      assert has_element?(view, "#payment-#{cash.id}", "$4.00")
      assert has_element?(view, "#collection-2026-11-01 [data-role=bought]", "$10.00")
      assert has_element?(view, "#collection-2026-11-01 [data-role=paid]", "$4.00")
      assert has_element?(view, "#collection-2026-11-01 [data-role=closing]", "$6.00")

      # The box crop only: <<1, 2, 3>>. Never the page image <<137, 80, 78, 71, 1>>.
      assert has_element?(
               view,
               "#purchase-#{purchase.id} img[src='data:image/png;base64,AQID']"
             )

      refute html =~ Base.encode64(<<137, 80, 78, 71, 1>>)
    end

    test "never shows another staff member's records", %{conn: conn} do
      staff = staff_fixture()
      other = staff_fixture()
      {_scan, own} = posted_scan(staff, "3.00")
      {_scan, theirs} = posted_scan(other, "9.99", %{original_file_name: "other.pdf"})

      conn = log_in(conn, identity: staff.sid)
      {:ok, view, html} = live(conn, ~p"/history")

      assert has_element?(view, "#purchase-#{own.id}")
      refute has_element?(view, "#purchase-#{theirs.id}")
      refute html =~ "9.99"

      {:ok, view, _html} = live(conn, ~p"/history?sid=#{other.sid}")
      refute has_element?(view, "#purchase-#{theirs.id}")
    end

    test "says so when there is no history yet", %{conn: conn} do
      staff = staff_fixture()

      {:ok, view, _html} = live(log_in(conn, identity: staff.sid), ~p"/history")

      assert has_element?(view, "#no-history")
    end
  end

  describe "price list" do
    test "lists available products by category", %{conn: conn} do
      staff = staff_fixture()
      tea = product_fixture(%{name: "Tea", price: "1.50", category: "Drinks"})
      gone = product_fixture(%{name: "Old biscuit", price: "0.80", available: false})

      {:ok, view, _html} = live(log_in(conn, identity: staff.sid), ~p"/prices")

      assert has_element?(view, "#product-#{tea.id}", "Tea")
      assert has_element?(view, "#product-#{tea.id}", "$1.50")
      assert has_element?(view, "#price-list", "Drinks")
      refute has_element?(view, "#product-#{gone.id}")
    end

    test "shows a product's photo, and a tile for a product without one", %{conn: conn} do
      staff = staff_fixture()
      tea = product_fixture(%{name: "Tea", price: "1.50", category: "Drinks"})
      chips = product_fixture(%{name: "Chips", price: "2.00", category: "Snacks"})
      {:ok, png} = Image.new!(8, 6, color: :red) |> Image.write(:memory, suffix: ".png")
      {:ok, _tea} = Products.put_image(tea, png)

      {:ok, view, _html} = live(log_in(conn, identity: staff.sid), ~p"/prices")

      assert has_element?(view, "#product-#{tea.id} img[src^='data:image/jpeg;base64,']")
      refute has_element?(view, "#product-#{chips.id} img")
      assert has_element?(view, "#product-#{chips.id} .pt-product-photo.is-empty")
      assert has_element?(view, "#product-#{chips.id}", "Snacks")
    end

    test "a product photo must be an image" do
      product = product_fixture()

      assert {:error, :not_an_image} = Products.put_image(product, "not a photo")
      assert {:error, :no_image} = Products.image(product)
    end
  end

  describe "admin pages" do
    test "staff cannot open admin pages and go to their portal instead", %{conn: conn} do
      staff = staff_fixture()
      conn = log_in(conn, identity: staff.sid)

      for path <- [
            "/admin",
            "/admin/scans",
            "/admin/staff",
            "/admin/poster",
            "/admin/sheets/print"
          ] do
        assert {:error, {:redirect, %{to: "/"}}} = live(conn, path)
      end
    end

    test "an admin who buys uses the same sign-in for the portal and admin pages", %{
      conn: conn
    } do
      staff = staff_fixture()
      posted_scan(staff, "5.00")
      conn = log_in(conn, identity: staff.sid, roles: [:system_admin])

      {:ok, view, _html} = live(conn, ~p"/")
      assert has_element?(view, "#balance", "$5.00")

      assert {:ok, _view, _html} = live(conn, "/admin/scans")
    end
  end

  describe "reminders" do
    test "shows the banner with the same text and level as the reminder, on every portal page", %{
      conn: conn
    } do
      staff = staff_fixture(%{email: "ada@example.com", not_in_directory: false})
      posted_scan(staff, "20.00", %{collected_on: ~D[2026-11-01]})
      reminder_settings()
      today(~D[2026-11-09])
      at = DateTime.new!(~D[2026-11-09], ~T[08:00:00], Chathams.Clock.zone())
      assert :ok = perform_job(Chathams.Reminders.Worker, %{}, inserted_at: at)

      conn = log_in(conn, identity: staff.sid)

      {:ok, view, _html} = live(conn, ~p"/")
      assert has_element?(view, "#reminder-banner", Settings.get(:reminder_text_normal))
      assert has_element?(view, "#reminder-banner", "$20.00")
      assert has_element?(view, "#reminder-banner", "$9.00")
      assert has_element?(view, "#reminder-claim-link", "Claim a bank transfer")

      {:ok, view, _html} = live(conn, ~p"/prices")
      assert has_element?(view, "#reminder-banner", Settings.get(:reminder_text_normal))

      {:ok, view, _html} = live(conn, ~p"/statement")
      assert has_element?(view, "#statement-open", "Reminded")
      assert has_element?(view, "#statement-open", "Normal")
    end

    test "keeps and escapes line breaks in the reminder text and bank details", %{conn: conn} do
      staff = staff_fixture(%{email: "ada@example.com", not_in_directory: false})
      posted_scan(staff, "20.00", %{collected_on: ~D[2026-11-01]})
      reminder_settings()
      Settings.ensure_exists!()

      Settings.get()
      |> Ecto.Changeset.change(
        reminder_text_normal: "First line\nSecond <line>",
        bank_details: "Bank: Chathams\nAcct: 12-3456"
      )
      |> Chathams.Repo.update!()

      today(~D[2026-11-09])
      assert :ok = perform_job(Chathams.Reminders.Worker, %{})

      {:ok, view, html} = live(log_in(conn, identity: staff.sid), ~p"/")

      assert has_element?(view, "#reminder-text.pt-linebreaks")
      assert html =~ "First line\nSecond &lt;line&gt;"
      refute html =~ "Second <line>"
      assert html =~ "Bank: Chathams\nAcct: 12-3456"
    end

    test "a staff member in credit sees no banner", %{conn: conn} do
      staff = staff_fixture(%{not_in_directory: false})

      {:ok, _payment} =
        Ledger.record_payment(%{
          staff_sid: staff.sid,
          amount: "2.00",
          method: "bank_transfer",
          received_on: ~D[2026-11-02]
        })

      {:ok, view, _html} = live(log_in(conn, identity: staff.sid), ~p"/")

      refute has_element?(view, "#reminder-banner")
    end

    test "a pending claim clears the banner and cancelling it brings the banner back", %{
      conn: conn
    } do
      staff = staff_fixture(%{email: "ada@example.com", not_in_directory: false})
      posted_scan(staff, "20.00", %{collected_on: ~D[2026-11-01]})
      reminder_settings()
      today(~D[2026-11-09])

      {:ok, view, _html} = live(log_in(conn, identity: staff.sid), ~p"/claims")
      assert has_element?(view, "#reminder-banner")

      view
      |> form("#claim-form", claim: %{amount: "15.00", paid_on: "2026-11-09", note: ""})
      |> render_submit()

      refute has_element?(view, "#reminder-banner")

      [claim] = Claims.list_claims(staff)
      view |> element("#cancel-claim-#{claim.id}") |> render_click()

      assert has_element?(view, "#reminder-banner")
    end
  end

  defp reminder_settings do
    Settings.ensure_exists!()
    |> Ecto.Changeset.change(
      reminder_limit: Decimal.new("9.00"),
      reminder_interval_weeks: 1,
      reminder_weekday: 1
    )
    |> Chathams.Repo.update!()
  end

  defp today(date) do
    Application.put_env(:chathams, Chathams.Clock, today: date)
    on_exit(fn -> Application.delete_env(:chathams, Chathams.Clock) end)
  end

  # Signs in the way the AD FS callback leaves a person: a Blank user with the
  # AD FS provider and the sid claim as `external_id`. `identity: nil` is a
  # local password user.
  defp log_in(conn, opts) do
    n = System.unique_integer([:positive])
    roles = Keyword.get(opts, :roles, [:member])

    {:ok, user} =
      case Keyword.fetch!(opts, :identity) do
        nil ->
          Blank.Accounts.register_user(%{
            email: "local-#{n}@example.com",
            password: "Str0ng!Passw0rd"
          })

        identity ->
          Blank.Accounts.create_ueberauth_user(%{
            email: "person-#{n}@example.com",
            name: "Person #{n}",
            provider: "adfs",
            external_uid: identity,
            external_id: identity
          })
      end

    {:ok, user} = user |> Ecto.Changeset.change(roles: roles) |> Chathams.Repo.update()
    token = Blank.Accounts.generate_user_session_token(user)
    Plug.Test.init_test_session(conn, %{"user_token" => token})
  end
end
