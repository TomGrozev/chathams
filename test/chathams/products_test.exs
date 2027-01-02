defmodule Chathams.ProductsTest do
  use Chathams.DataCase, async: true

  alias Blank.Audit
  alias Blank.Audit.AuditLog
  alias Chathams.Products
  alias Chathams.Products.Product

  import Chathams.ProductsFixtures

  describe "list_products/0" do
    test "returns every product ordered by category then name" do
      product_fixture(%{name: "Banana", category: "Fruit"})
      product_fixture(%{name: "Apple", category: "Fruit"})
      product_fixture(%{name: "Bread", category: "Bakery"})
      product_fixture(%{name: "Salt", category: nil})

      assert Enum.map(Products.list_products(), & &1.name) == [
               "Bread",
               "Apple",
               "Banana",
               "Salt"
             ]
    end
  end

  describe "list_price_list/0" do
    test "groups only available products by category, then by name" do
      product_fixture(%{name: "Banana", category: "Fruit"})
      product_fixture(%{name: "Apple", category: "Fruit"})
      product_fixture(%{name: "Bread", category: "Bakery"})
      product_fixture(%{name: "Salt", category: nil})
      product_fixture(%{name: "Zucchini", category: "Fruit", available: false})

      assert [
               {"Bakery", [%Product{name: "Bread"}]},
               {"Fruit", [%Product{name: "Apple"}, %Product{name: "Banana"}]},
               {"Other", [%Product{name: "Salt"}]}
             ] = Products.list_price_list()
    end

    test "puts uncategorised products in the one Other group" do
      product_fixture(%{name: "Salt", category: nil})
      product_fixture(%{name: "Olives", category: "Other"})
      product_fixture(%{name: "Bread", category: "Bakery"})

      assert [
               {"Bakery", [%Product{name: "Bread"}]},
               {"Other", [%Product{name: "Olives"}, %Product{name: "Salt"}]}
             ] = Products.list_price_list()
    end

    test "returns no groups when no product is available" do
      product_fixture(%{available: false})

      assert Products.list_price_list() == []
    end
  end

  describe "get_product!/1" do
    test "returns the product with the given id" do
      product = product_fixture()

      assert Products.get_product!(product.id) == product
    end
  end

  describe "create_product/1" do
    test "stores the product and writes an audit log entry" do
      assert {:ok, %Product{} = product} =
               Products.create_product(%{
                 name: "Milk",
                 price: "2.35",
                 category: "Dairy"
               })

      assert product.name == "Milk"
      assert product.price == Decimal.new("2.35")
      assert product.category == "Dairy"
      assert product.available

      assert [log] = Audit.list_all(where: [action: "product.create"])
      assert log.params == %{"item_id" => product.id}
      assert log.user_agent == "SYSTEM"
    end

    test "stores the price with two decimal places" do
      assert {:ok, product} = Products.create_product(%{name: "Milk", price: "2.5"})

      assert Decimal.equal?(product.price, Decimal.new("2.50"))
    end

    test "accepts a product without a category" do
      assert {:ok, %Product{category: nil}} =
               Products.create_product(%{name: "Salt", price: "0.90"})
    end

    test "rejects a product without a name" do
      assert {:error, changeset} =
               Products.create_product(%{name: nil, price: "0.90"})

      assert errors_on(changeset)[:name]
    end

    test "rejects a product without a price" do
      assert {:error, changeset} =
               Products.create_product(%{name: "Milk", price: nil})

      assert errors_on(changeset)[:price]
    end

    test "rejects a negative price" do
      assert {:error, changeset} =
               Products.create_product(%{name: "Milk", price: "-0.01"})

      assert errors_on(changeset)[:price]
    end

    test "rejects a price with more than two decimal places" do
      assert {:error, changeset} =
               Products.create_product(%{name: "Milk", price: "1.204"})

      assert errors_on(changeset)[:price] == ["must have at most two decimal places"]
    end

    test "rejects a price above the column range" do
      assert {:error, changeset} =
               Products.create_product(%{name: "Milk", price: "100000000"})

      assert errors_on(changeset)[:price] == ["must be less than or equal to 99999999.99"]
    end
  end

  describe "update_product/2" do
    test "changes the price and writes an audit log entry" do
      product = product_fixture(%{price: "2.50"})

      assert {:ok, %Product{} = updated} =
               Products.update_product(product, %{price: "3.25"})

      assert updated.price == Decimal.new("3.25")
      assert Products.get_product!(product.id).price == Decimal.new("3.25")

      assert [log] = Audit.list_all(where: [action: "product.update"])
      assert log.params == %{"item_id" => product.id}

      assert [price_log] = Audit.list_all(where: [action: "app.product_price_changed"])

      assert price_log.params == %{
               "product_id" => product.id,
               "old_price" => "2.50",
               "new_price" => "3.25"
             }
    end

    test "writes no price change entry when the update leaves the price alone" do
      product = product_fixture(%{price: "2.50"})

      assert {:ok, %Product{name: "Renamed"}} =
               Products.update_product(product, %{name: "Renamed"})

      assert Audit.list_all(where: [action: "app.product_price_changed"]) == []
    end

    test "keeps the old price when the price change entry cannot be written" do
      product = product_fixture(%{price: "2.50"})
      audit_context = %{AuditLog.system() | params: %{unwritable: self()}}

      assert catch_error(Products.update_product(product, %{price: "3.25"}, audit_context))

      assert Products.get_product!(product.id).price == Decimal.new("2.50")
      assert Audit.list_all(where: [action: "app.product_price_changed"]) == []
    end

    test "changes availability and writes an audit log entry" do
      product = product_fixture(%{available: true})

      assert {:ok, %Product{available: false}} =
               Products.update_product(product, %{available: false})

      assert [log] = Audit.list_all(where: [action: "product.update"])
      assert log.params == %{"item_id" => product.id}
    end

    test "with invalid data keeps the product and writes no audit log entry" do
      product = product_fixture(%{name: "Milk"})

      assert {:error, changeset} = Products.update_product(product, %{name: nil})

      assert errors_on(changeset)[:name]
      assert Products.get_product!(product.id).name == "Milk"
      assert Audit.list_all(where: [action: "product.update"]) == []
    end
  end

  describe "delete_product/1" do
    test "deletes the product and writes an audit log entry" do
      product = product_fixture()

      assert {:ok, %Product{}} = Products.delete_product(product)
      assert_raise Ecto.NoResultsError, fn -> Products.get_product!(product.id) end

      assert [log] = Audit.list_all(where: [action: "product.delete"])
      assert log.params == %{"item_id" => product.id}
    end
  end

  describe "change_product/2" do
    test "returns a product changeset" do
      assert %Ecto.Changeset{} = Products.change_product(%Product{})
    end
  end
end
