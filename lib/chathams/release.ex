defmodule Chathams.Release do
  @moduledoc """
  Release tasks that run in the image without Mix.
  """

  require Logger

  alias Blank.Accounts
  alias Blank.Accounts.User
  alias Blank.Audit.AuditLog

  @app :chathams

  @doc """
  Creates each configured database when it does not exist yet.

  A database user that may not create databases logs an error and continues,
  so `migrate/0` can still run against an existing database.
  """
  @spec create() :: :ok
  def create do
    load_app()

    for repo <- repos() do
      {:ok, _} = repo.__adapter__().ensure_all_started(repo.config(), :temporary)

      case repo.__adapter__().storage_up(repo.config()) do
        :ok ->
          :ok

        {:error, :already_up} ->
          :ok

        {:error, reason} ->
          Logger.error("could not create database for #{inspect(repo)}: #{inspect(reason)}")
          :ok
      end
    end

    :ok
  end

  @doc """
  Runs every pending migration on each configured database.
  """
  @spec migrate() :: :ok
  def migrate do
    load_app()

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end

    :ok
  end

  @doc """
  Rolls back the given repository to the given migration version.
  """
  @spec rollback(module(), non_neg_integer()) :: :ok
  def rollback(repo, version) do
    load_app()

    {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))

    :ok
  end

  @doc """
  Creates an admin who signs in with an email address and password.

  Reads `ADMIN_EMAIL` and `ADMIN_PASSWORD` from the environment so the
  password never appears on the command line or in the log.
  """
  @spec create_admin() :: :ok
  def create_admin do
    load_app()
    email = required_env("ADMIN_EMAIL")
    password = required_env("ADMIN_PASSWORD")

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &register_admin(&1, email, password))
    end

    :ok
  end

  defp register_admin(repo, email, password) do
    {:ok, :ok} =
      repo.transaction(fn ->
        case repo.get_by(User, email: email) do
          nil -> register_new_admin(repo, email, password)
          %User{roles: roles} -> ensure_admin!(email, roles)
        end
      end)

    :ok
  end

  defp ensure_admin!(email, roles) do
    if :admin in roles do
      Logger.info("admin #{email} already exists")
      :ok
    else
      raise "#{email} already belongs to a user who is not an admin; refusing to change its roles"
    end
  end

  # Raising inside the transaction rolls back the user insert when the role
  # grant fails, so a rerun starts from a clean slate.
  defp register_new_admin(repo, email, password) do
    case Accounts.register_user(%{email: email, password: password}, repo: repo) do
      {:ok, user} ->
        grant_new_admin!(email, user)

      {:error, %Ecto.Changeset{} = changeset} ->
        raise "could not create admin #{email}: #{inspect(changeset.errors)}"
    end
  end

  defp grant_new_admin!(email, user) do
    case grant_admin(user) do
      {:ok, _user} ->
        Logger.info("created admin #{email}")
        :ok

      {:error, %Ecto.Changeset{} = changeset} ->
        raise "could not grant admin to #{email}: #{inspect(changeset.errors)}"
    end
  end

  defp grant_admin(user) do
    Accounts.update_roles(user, [:admin],
      source: "release",
      audit_context: AuditLog.system()
    )
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    # Many platforms require SSL when connecting to the database
    Application.ensure_all_started(:ssl)
    # Release tasks start from the start_clean boot script, so Blank's
    # application (and the PubSub blank's audit log broadcasts on) is not
    # running yet.
    {:ok, _} = Application.ensure_all_started(:blank)
    Application.ensure_loaded(@app)
  end

  defp required_env(name) do
    case System.get_env(name) do
      value when value in [nil, ""] ->
        raise """
        environment variable #{name} is missing.
        See README.md, section "Deploy", for the first-admin command.
        """

      value ->
        value
    end
  end
end
