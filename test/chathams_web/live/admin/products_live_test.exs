defmodule ChathamsWeb.Admin.ProductsLiveTest do
  # Not async: the shared DB sandbox lets the LiveView process read and write
  # through the same connection as the test.
  use ChathamsWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Chathams.ProductsFixtures

  alias Blank.Audit
  alias Chathams.Products

  setup %{conn: conn} do
    {:ok, conn, user} = log_in_admin(conn)
    {:ok, conn: conn, user: user}
  end

  describe "the products page" do
    test "lists the products with a link to the price poster", %{conn: conn} do
      product_fixture(%{name: "Milk", price: "2.35", category: "Dairy"})

      {:ok, view, _html} = live(conn, "/admin/products")
      html = render_async(view)

      assert html =~ "Milk"
      assert html =~ "2.35"
      assert html =~ "Dairy"
      assert has_element?(view, ~s|a[href="/admin/poster"]|)
    end

    test "creates a product and writes an audit log entry", %{conn: conn, user: user} do
      {:ok, view, _html} = live(conn, "/admin/products/new")

      view
      |> form("#product-form",
        item_params: %{name: "Milk", price: "2.35", category: "Dairy"}
      )
      |> render_submit()

      assert [product] = Products.list_products()
      assert product.name == "Milk"
      assert product.price == Decimal.new("2.35")
      assert product.category == "Dairy"
      assert product.available

      assert [log] = Audit.list_all(where: [action: "product.create"])
      assert log.params == %{"item_id" => product.id}
      assert log.actor_email == user.email
    end

    test "changes a price and writes an audit log entry", %{conn: conn, user: user} do
      product = product_fixture(%{price: "2.50"})

      {:ok, view, _html} = live(conn, "/admin/products/#{product.id}/edit")

      view
      |> form("#product-form", item_params: %{price: "3.75"})
      |> render_submit()

      assert Products.get_product!(product.id).price == Decimal.new("3.75")

      assert [log] = Audit.list_all(where: [action: "product.update"])
      assert log.params == %{"item_id" => product.id}
      assert log.actor_email == user.email

      assert [price_log] = Audit.list_all(where: [action: "app.product_price_changed"])

      assert price_log.params == %{
               "product_id" => product.id,
               "old_price" => "2.50",
               "new_price" => "3.75"
             }

      assert price_log.actor_email == user.email
    end

    test "hides a product by clearing its available flag", %{conn: conn} do
      product = product_fixture(%{available: true})

      {:ok, view, _html} = live(conn, "/admin/products/#{product.id}/edit")

      view
      |> form("#product-form", item_params: %{available: "false"})
      |> render_submit()

      refute Products.get_product!(product.id).available
      assert [_log] = Audit.list_all(where: [action: "product.update"])
      assert Audit.list_all(where: [action: "app.product_price_changed"]) == []
    end

    test "uploads a photo with the product, shows it, and removes it", %{conn: conn} do
      product = product_fixture()
      {:ok, png} = Image.new!(8, 6, color: :blue) |> Image.write(:memory, suffix: ".png")

      {:ok, view, _html} = live(conn, "/admin/products/#{product.id}/edit")

      photo =
        file_input(view, "#product-form", :image, [
          %{name: "tea.png", content: png, type: "image/png"}
        ])

      render_upload(photo, "tea.png")
      view |> form("#product-form") |> render_submit()

      assert %{image_key: "products/" <> _} = Products.get_product!(product.id)
      assert [_log] = Audit.list_all(where: [action: "app.product_image_changed"])

      {:ok, view, _html} = live(conn, "/admin/products/#{product.id}/edit")
      assert has_element?(view, "#product-photo-current[src^='data:image/jpeg;base64,']")

      view |> element("#remove-product-photo") |> render_click()

      assert %{image_key: nil} = Products.get_product!(product.id)
      refute has_element?(view, "#product-photo-current")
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
