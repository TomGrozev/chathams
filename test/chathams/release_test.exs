defmodule Chathams.ReleaseTest do
  use Chathams.DataCase, async: false

  alias Blank.Accounts.User

  test "create_admin starts the Blank application and grants the admin role" do
    :ok = Application.stop(:blank)
    refute Process.whereis(Blank.PubSub)

    System.put_env("ADMIN_EMAIL", "release-admin@example.com")
    System.put_env("ADMIN_PASSWORD", "CorrectHorse42!")

    on_exit(fn ->
      System.delete_env("ADMIN_EMAIL")
      System.delete_env("ADMIN_PASSWORD")
      {:ok, _apps} = Application.ensure_all_started(:blank)
    end)

    assert :ok = Chathams.Release.create_admin()
    assert Process.whereis(Blank.PubSub)
    assert %{roles: [:admin]} = Repo.get_by!(User, email: "release-admin@example.com")
  end
end
