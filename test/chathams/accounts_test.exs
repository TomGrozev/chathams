defmodule Chathams.AccountsTest do
  use Chathams.DataCase

  alias Chathams.Accounts
  alias Chathams.Accounts.Staff
  alias Chathams.Repo

  import Chathams.AccountsFixtures

  describe "staff" do
    @invalid_attrs %{sid: nil, first_name: nil, last_name: nil}

    test "list_staff/0 returns all staff with the full name" do
      staff = staff_fixture()

      assert [listed] = Accounts.list_staff()
      assert listed.sid == staff.sid
      assert listed.full_name == "some first_name some last_name"
    end

    test "get_staff!/1 returns the staff with given sid" do
      staff = staff_fixture()
      assert Accounts.get_staff!(staff.sid) == staff
    end

    test "get_staff!/1 raises for a sid that is not a binary" do
      assert_raise ArgumentError, fn -> Accounts.get_staff!(123) end
    end

    test "create_staff/1 stores the sid in capitals" do
      valid_attrs = %{
        sid: "abc1234",
        first_name: "some first_name",
        last_name: "some last_name",
        email: "person@example.com"
      }

      assert {:ok, %Staff{} = staff} = Accounts.create_staff(valid_attrs)
      assert staff.sid == "ABC1234"
      assert staff.first_name == "some first_name"
      assert staff.last_name == "some last_name"
      assert staff.email == "person@example.com"
    end

    test "create_staff/1 trims the sid before storing it" do
      assert {:ok, %Staff{} = staff} =
               Accounts.create_staff(%{
                 sid: " abc1234 ",
                 first_name: "some first_name",
                 last_name: "some last_name"
               })

      assert staff.sid == "ABC1234"
    end

    test "create_staff/1 marks a hand-created staff member as not in Directory" do
      assert {:ok, %Staff{not_in_directory: true}} = Accounts.create_staff(valid_attrs())
    end

    test "create_staff/1 rejects an sid that is not seven characters" do
      for sid <- ["ABC123", "ABC12345"] do
        assert {:error, changeset} = Accounts.create_staff(valid_attrs(%{sid: sid}))
        assert errors_on(changeset)[:sid]
      end
    end

    test "create_staff/1 rejects an sid that does not start with letters" do
      assert {:error, changeset} = Accounts.create_staff(valid_attrs(%{sid: "1ABCDEF"}))
      assert errors_on(changeset)[:sid]
    end

    test "create_staff/1 rejects an sid with characters other than letters and digits" do
      for sid <- ["ABC-123", "ABC 123", "ABC_123"] do
        assert {:error, changeset} = Accounts.create_staff(valid_attrs(%{sid: sid}))
        assert errors_on(changeset)[:sid]
      end
    end

    test "create_staff/1 with invalid data returns error changeset" do
      assert {:error, %Ecto.Changeset{}} = Accounts.create_staff(@invalid_attrs)
    end

    test "create_staff/1 rejects a duplicate sid" do
      staff = staff_fixture()

      assert {:error, changeset} =
               Accounts.create_staff(valid_attrs(%{sid: staff.sid}))

      assert errors_on(changeset)[:sid] == ["has already been taken"]
    end

    test "update_staff/2 with valid data updates the staff" do
      staff = staff_fixture()

      update_attrs = %{
        first_name: "some updated first_name",
        last_name: "some updated last_name",
        email: "updated@example.com"
      }

      assert {:ok, %Staff{} = staff} = Accounts.update_staff(staff, update_attrs)
      assert staff.first_name == "some updated first_name"
      assert staff.last_name == "some updated last_name"
      assert staff.email == "updated@example.com"
    end

    test "update_staff/2 with invalid data returns error changeset" do
      staff = staff_fixture()
      assert {:error, %Ecto.Changeset{}} = Accounts.update_staff(staff, @invalid_attrs)
      assert Accounts.get_staff!(staff.sid) == staff
    end

    test "change_staff/1 returns a staff changeset" do
      staff = staff_fixture()
      assert %Ecto.Changeset{} = Accounts.change_staff(staff)
    end
  end

  describe "correcting an sid" do
    test "update_staff/2 moves every related row to the new sid" do
      staff = staff_fixture(%{sid: "OLD1234"})
      create_staff_reference_table()
      insert_staff_reference(staff.sid)

      assert {:ok, %Staff{sid: "NEW1234"}} =
               Accounts.update_staff(staff, %{sid: "new1234"})

      assert referenced_sids() == ["NEW1234"]
    end

    test "update_staff/2 rejects a corrected sid that is not valid" do
      staff = staff_fixture()
      assert {:error, changeset} = Accounts.update_staff(staff, %{sid: "bad"})
      assert errors_on(changeset)[:sid]
    end
  end

  describe "deactivation" do
    test "deactivate_staff/1 sets deactivated_at and keeps the staff member" do
      staff = staff_fixture()

      assert {:ok, %Staff{} = deactivated} = Accounts.deactivate_staff(staff)
      assert %DateTime{} = deactivated.deactivated_at
      assert Accounts.get_staff!(staff.sid).deactivated_at == deactivated.deactivated_at
    end
  end

  describe "deleting staff" do
    test "delete_staff/1 deletes a staff member with no history" do
      staff = staff_fixture()

      assert {:ok, %Staff{}} = Accounts.delete_staff(staff)
      assert_raise Ecto.NoResultsError, fn -> Accounts.get_staff!(staff.sid) end
    end

    test "delete_staff/1 keeps a staff member with history" do
      staff = staff_fixture()
      create_staff_reference_table()
      insert_staff_reference(staff.sid)

      assert {:error, :has_history} = Accounts.delete_staff(staff)
      assert Accounts.get_staff!(staff.sid).sid == staff.sid
    end
  end

  describe "import_staff_csv/1" do
    test "imports every valid row and stores the sids in capitals" do
      csv = """
      sid,first_name,last_name,email
      abc1234,Ada,Lovelace,ada@example.com
      TST0002,Alan,Turing,
      """

      assert {:ok, [ada, alan]} = Accounts.import_staff_csv(csv)
      assert ada.sid == "ABC1234"
      assert ada.first_name == "Ada"
      assert ada.email == "ada@example.com"
      assert alan.sid == "TST0002"
      assert alan.email == nil
      assert length(Accounts.list_staff()) == 2
    end

    test "imports no rows when a row is invalid" do
      csv = """
      sid,first_name,last_name,email
      bad,Ada,Lovelace,ada@example.com
      TST0002,Alan,Turing,alan@example.com
      """

      assert {:error, [{2, changeset}]} = Accounts.import_staff_csv(csv)
      assert errors_on(changeset)[:sid]
      assert Accounts.list_staff() == []
    end

    test "imports no rows when the file repeats an sid" do
      csv = """
      sid,first_name,last_name,email
      TST0002,Alan,Turing,alan@example.com
      tst0002,Ada,Lovelace,ada@example.com
      """

      assert {:error, [{3, changeset}]} = Accounts.import_staff_csv(csv)
      assert errors_on(changeset)[:sid] == ["has already been taken"]
      assert Accounts.list_staff() == []
    end

    test "imports no rows when an sid already exists" do
      staff = staff_fixture(%{sid: "TST0002"})

      csv = """
      sid,first_name,last_name,email
      TST0002,Ada,Lovelace,ada@example.com
      """

      assert {:error, [{2, changeset}]} = Accounts.import_staff_csv(csv)
      assert errors_on(changeset)[:sid] == ["has already been taken"]
      assert length(Accounts.list_staff()) == 1
      assert Accounts.get_staff!(staff.sid).first_name == "some first_name"
    end
  end

  # A stand-in for the history tables later tickets add. The foreign key shape
  # is the contract this ticket owns: an sid correction cascades, a delete is
  # refused while related rows exist.
  defp create_staff_reference_table do
    Repo.query!("""
    CREATE TABLE staff_reference_probe (
      id bigserial PRIMARY KEY,
      sid varchar(7) NOT NULL REFERENCES staff(sid) ON UPDATE CASCADE ON DELETE RESTRICT
    )
    """)
  end

  defp insert_staff_reference(sid) do
    Repo.query!("INSERT INTO staff_reference_probe (sid) VALUES ($1)", [sid])
  end

  defp referenced_sids do
    %{rows: rows} = Repo.query!("SELECT sid FROM staff_reference_probe")
    Enum.map(rows, fn [sid] -> sid end)
  end

  defp valid_attrs(overrides \\ %{}) do
    Map.merge(
      %{sid: "ABC1234", first_name: "some first_name", last_name: "some last_name"},
      overrides
    )
  end
end
