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

  test "a failed grant leaves no user and a rerun creates the admin" do
    authorization = Application.get_env(:blank, :authorization)

    on_exit(fn ->
      Application.put_env(:blank, :authorization, authorization)
      Blank.Config.compute_and_cache_allowed_roles()
    end)

    Application.put_env(:blank, :authorization, Keyword.put(authorization, :roles, []))
    Blank.Config.compute_and_cache_allowed_roles()

    System.put_env("ADMIN_EMAIL", "failed-grant@example.com")
    System.put_env("ADMIN_PASSWORD", "CorrectHorse42!")

    on_exit(fn ->
      System.delete_env("ADMIN_EMAIL")
      System.delete_env("ADMIN_PASSWORD")
    end)

    assert_raise RuntimeError, ~r/could not grant admin/, fn ->
      Chathams.Release.create_admin()
    end

    assert Repo.get_by(User, email: "failed-grant@example.com") == nil

    Application.put_env(:blank, :authorization, authorization)
    Blank.Config.compute_and_cache_allowed_roles()

    assert :ok = Chathams.Release.create_admin()
    assert %{roles: [:admin]} = Repo.get_by!(User, email: "failed-grant@example.com")
    assert Repo.aggregate(User, :count) == 1
  end

  test "create_admin refuses an existing address whose roles are empty" do
    {:ok, user} =
      Blank.Accounts.register_user(%{
        email: "roleless@example.com",
        password: "CorrectHorse42!"
      })

    assert user.roles == []

    System.put_env("ADMIN_EMAIL", "roleless@example.com")
    System.put_env("ADMIN_PASSWORD", "CorrectHorse42!")

    on_exit(fn ->
      System.delete_env("ADMIN_EMAIL")
      System.delete_env("ADMIN_PASSWORD")
    end)

    assert_raise RuntimeError, ~r/not an admin/, fn -> Chathams.Release.create_admin() end
    assert %{roles: []} = Repo.get_by!(User, email: "roleless@example.com")
  end

  test "create_admin is a no-op for an existing admin" do
    {:ok, user} =
      Blank.Accounts.register_user(%{
        email: "existing-admin@example.com",
        password: "CorrectHorse42!"
      })

    user |> Ecto.Changeset.change(roles: [:admin]) |> Repo.update!()

    System.put_env("ADMIN_EMAIL", "existing-admin@example.com")
    System.put_env("ADMIN_PASSWORD", "CorrectHorse42!")

    on_exit(fn ->
      System.delete_env("ADMIN_EMAIL")
      System.delete_env("ADMIN_PASSWORD")
    end)

    assert :ok = Chathams.Release.create_admin()
    assert %{roles: [:admin]} = Repo.get_by!(User, email: "existing-admin@example.com")
    assert Repo.aggregate(User, :count) == 1
  end

  test "create_admin refuses an address that belongs to an ordinary user" do
    {:ok, user} =
      Blank.Accounts.register_user(%{
        email: "ordinary@example.com",
        password: "CorrectHorse42!"
      })

    user |> Ecto.Changeset.change(roles: [:member]) |> Repo.update!()

    System.put_env("ADMIN_EMAIL", "ordinary@example.com")
    System.put_env("ADMIN_PASSWORD", "CorrectHorse42!")

    on_exit(fn ->
      System.delete_env("ADMIN_EMAIL")
      System.delete_env("ADMIN_PASSWORD")
    end)

    assert_raise RuntimeError, ~r/not an admin/, fn -> Chathams.Release.create_admin() end
    assert %{roles: [:member]} = Repo.get_by!(User, email: "ordinary@example.com")
  end
end
