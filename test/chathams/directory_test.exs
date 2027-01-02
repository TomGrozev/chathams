defmodule Chathams.DirectoryTest do
  # Not async: the in-memory adapter is one named Agent shared by every test.
  use ExUnit.Case, async: false

  alias Chathams.Directory

  import Chathams.DirectoryFixtures

  setup do
    start_supervised!(Chathams.Directory.InMemory)
    :ok
  end

  describe "search/1" do
    test "finds an entry by sid" do
      entry = entry_fixture(%{sid: "ABC1234"})

      assert {:ok, [found]} = Directory.search("abc12")
      assert found == entry
    end

    test "finds an entry by name" do
      entry = entry_fixture(%{first_name: "Grace", last_name: "Hopper"})

      assert {:ok, [found]} = Directory.search("hop")
      assert found == entry
    end

    test "returns no entries for a blank query" do
      entry_fixture()

      assert {:ok, []} = Directory.search("   ")
    end

    test "returns no entries when nothing matches" do
      entry_fixture()

      assert {:ok, []} = Directory.search("nobody")
    end
  end

  describe "lookup/1" do
    test "finds an entry by sid regardless of case" do
      entry = entry_fixture(%{sid: "ABC1234"})

      assert {:ok, found} = Directory.lookup("abc1234")
      assert found == entry
    end

    test "reports an unknown sid" do
      assert {:error, :not_found} = Directory.lookup("NOPE123")
    end
  end

  describe "sid_attribute/0" do
    test "defaults to sAMAccountName" do
      assert Directory.sid_attribute() == "sAMAccountName"
    end

    test "reads the running config" do
      config = Application.fetch_env!(:chathams, Directory)
      on_exit(fn -> Application.put_env(:chathams, Directory, config) end)

      Application.put_env(:chathams, Directory, Keyword.put(config, :sid_attribute, "uid"))

      assert Directory.sid_attribute() == "uid"
    end
  end
end
