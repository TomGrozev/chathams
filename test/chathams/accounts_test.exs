defmodule Chathams.AccountsTest do
  use Chathams.DataCase

  alias Chathams.Accounts
  alias Chathams.Accounts.Staff
  alias Chathams.Repo

  import Chathams.AccountsFixtures
  import Chathams.DirectoryFixtures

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

  describe "get_staff_by_identity/1" do
    test "a signed-in identity that matches a sid, trimmed and in capitals, is that staff member" do
      staff = staff_fixture(%{sid: "ABC1234"})

      assert Accounts.get_staff_by_identity(" abc1234 ") == staff
      assert Accounts.get_staff_by_identity("ABC1234") == staff
    end

    test "an identity that matches no sid, or no identity at all, is not staff" do
      staff_fixture(%{sid: "ABC1234"})

      assert Accounts.get_staff_by_identity("XYZ9999") == nil
      assert Accounts.get_staff_by_identity("  ") == nil
      assert Accounts.get_staff_by_identity(nil) == nil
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

  describe "import_directory_staff/1" do
    setup do
      start_supervised!(Chathams.Directory.InMemory)
      :ok
    end

    test "copies the sid, first name, last name and email" do
      entry =
        entry_fixture(%{
          sid: "IMP1234",
          first_name: "Ada",
          last_name: "Byron",
          email: "ada.byron@example.com"
        })

      summary = Accounts.import_directory_staff([entry])

      assert [%Staff{} = staff] = summary.imported
      assert staff.sid == "IMP1234"
      assert staff.first_name == "Ada"
      assert staff.last_name == "Byron"
      assert staff.email == "ada.byron@example.com"
      refute staff.not_in_directory
      assert summary.linked == []
      assert summary.skipped == []
      assert summary.errors == []
    end

    test "imports several entries in one call" do
      first = entry_fixture(%{sid: "ONE0001"})
      second = entry_fixture(%{sid: "TWO0002"})

      summary = Accounts.import_directory_staff([first, second])

      assert summary.imported |> Enum.map(& &1.sid) |> Enum.sort() == ["ONE0001", "TWO0002"]
      assert Repo.aggregate(Staff, :count) == 2
    end

    test "links a staff member marked not in Directory and clears the mark" do
      existing = staff_fixture(%{sid: "LNK1234", first_name: "Hand", last_name: "Made"})
      assert existing.not_in_directory

      entry =
        entry_fixture(%{
          sid: "LNK1234",
          first_name: "Ada",
          last_name: "Byron",
          email: "ada.byron@example.com"
        })

      summary = Accounts.import_directory_staff([entry])

      assert summary.imported == []
      assert [linked] = summary.linked
      assert linked.sid == "LNK1234"
      assert linked.first_name == "Ada"
      assert linked.last_name == "Byron"
      assert linked.email == "ada.byron@example.com"
      refute linked.not_in_directory
      assert Repo.aggregate(Staff, :count) == 1
    end

    test "skips an sid that is already in the Directory" do
      staff = staff_fixture(%{sid: "SKP1234", first_name: "Keep"})
      {:ok, _staff} = Accounts.update_staff(staff, %{not_in_directory: false})

      entry = entry_fixture(%{sid: "SKP1234", first_name: "Changed"})

      summary = Accounts.import_directory_staff([entry])

      assert summary.imported == []
      assert summary.linked == []
      assert summary.skipped == ["SKP1234"]
      assert Accounts.get_staff!("SKP1234").first_name == "Keep"
      assert Repo.aggregate(Staff, :count) == 1
    end

    test "matches an existing sid whatever the Directory entry's case" do
      staff = staff_fixture(%{sid: "CSE1234"})
      assert staff.not_in_directory

      entry = entry_fixture(%{sid: "cse1234"})

      summary = Accounts.import_directory_staff([entry])

      assert [linked] = summary.linked
      assert linked.sid == "CSE1234"
      refute linked.not_in_directory
      assert Repo.aggregate(Staff, :count) == 1
    end

    test "linking an entry with no email keeps the typed email" do
      staff = staff_fixture(%{sid: "NOE1234", email: "typed@example.com"})
      assert staff.not_in_directory

      entry = entry_fixture(%{sid: "NOE1234", email: nil})

      summary = Accounts.import_directory_staff([entry])

      assert [linked] = summary.linked
      assert linked.email == "typed@example.com"
    end
  end

  describe "import_staff_csv/1" do
    test "reads an Excel UTF-8 file and headers with spaces" do
      csv = "\uFEFFsid, first_name, last_name, email\r\nABC1234,Zoë,Lovelace,zoe@example.com\r\n"

      assert {:ok, [staff]} = Accounts.import_staff_csv(csv)
      assert staff.sid == "ABC1234"
      assert staff.first_name == "Zoë"
      assert staff.email == "zoe@example.com"
    end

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

    test "returns an error for an empty or header-only file" do
      assert {:error, :empty} = Accounts.import_staff_csv("")
      assert {:error, :empty} = Accounts.import_staff_csv("sid,first_name,last_name,email\n")
      assert Accounts.list_staff() == []
    end

    test "lists every failed row with its line number and reason" do
      csv = """
      sid,first_name,last_name,email
      bad,Ada,Lovelace,ada@example.com
      TST0002,Alan,Turing,alan@example.com
      TST0003,,Turing,alan@example.com
      """

      assert {:error, [{2, sid_changeset}, {4, name_changeset}]} =
               Accounts.import_staff_csv(csv)

      assert errors_on(sid_changeset)[:sid]
      assert errors_on(name_changeset)[:first_name] == ["can't be blank"]
      assert Accounts.list_staff() == []
    end

    test "lists every row that repeats an existing sid" do
      staff_fixture(%{sid: "TST0002"})
      staff_fixture(%{sid: "TST0003"})

      csv = """
      sid,first_name,last_name,email
      TST0002,Ada,Lovelace,ada@example.com
      TST0003,Alan,Turing,alan@example.com
      """

      assert {:error, [{2, first}, {3, second}]} = Accounts.import_staff_csv(csv)
      assert errors_on(first)[:sid] == ["has already been taken"]
      assert errors_on(second)[:sid] == ["has already been taken"]
      assert length(Accounts.list_staff()) == 2
    end

    test "rejects missing headers, malformed CSV and non-UTF-8 content" do
      assert {:error, :missing_headers} =
               Accounts.import_staff_csv("sid,first_name,last_name\nABC1234,Ada,Lovelace\n")

      assert {:error, :malformed_csv} =
               Accounts.import_staff_csv("sid,first_name,last_name,email\n\"ABC1234,Ada\n")

      assert {:error, :invalid_encoding} = Accounts.import_staff_csv(<<0xFF, 0xFE>>)
      assert Accounts.list_staff() == []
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
