defmodule ChathamsWeb.Admin.PosterLiveTest do
  # Not async: the shared DB sandbox lets the LiveView process read through the
  # same connection as the test.
  use ChathamsWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Chathams.ProductsFixtures

  alias Chathams.Clock

  setup %{conn: conn} do
    previous = Application.get_env(:chathams, Clock)

    on_exit(fn ->
      case previous do
        nil -> Application.delete_env(:chathams, Clock)
        value -> Application.put_env(:chathams, Clock, value)
      end
    end)

    {:ok, conn, _user} = log_in_admin(conn)
    {:ok, conn: conn}
  end

  describe "the price poster" do
    test "shows available products grouped by category, then sorted by name", %{conn: conn} do
      product_fixture(%{name: "Banana", category: "Fruit", price: "0.40"})
      product_fixture(%{name: "Bread", category: "Bakery", price: "2.00"})
      product_fixture(%{name: "Apple", category: "Fruit", price: "0.50"})
      product_fixture(%{name: "Zucchini", category: "Fruit", price: "1.20", available: false})
      product_fixture(%{name: "Salt", category: nil, price: "0.90"})

      {:ok, _view, html} = live(conn, "/admin/poster")

      refute html =~ "Zucchini"

      assert in_order?(html, [
               "Bakery",
               "Bread",
               "Fruit",
               "Apple",
               "Banana",
               "Other",
               "Salt"
             ])
    end

    test "marks the poster with the print date", %{conn: conn} do
      Application.put_env(:chathams, Clock, today: ~D[2030-01-15])

      {:ok, _view, html} = live(conn, "/admin/poster")

      assert html =~ "Prices as of 15 January 2030"
    end

    test "prints prices the way the price list does", %{conn: conn} do
      tea = product_fixture(%{name: "Tea", category: "Drinks", price: "1.5"})

      {:ok, view, _html} = live(conn, "/admin/poster")

      assert has_element?(view, "#poster-product-#{tea.id}", "$1.50")
    end

    test "is an A4 portrait print page with millimetre sizes", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/admin/poster")

      assert html =~ "size: A4 portrait"
      assert html =~ ~r/\d+mm/
    end
  end

  defp in_order?(html, phrases) do
    positions =
      Enum.map(phrases, fn phrase ->
        case :binary.match(html, phrase) do
          {position, _length} -> position
          :nomatch -> flunk("#{phrase} is not in the poster")
        end
      end)

    positions == Enum.sort(positions)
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
