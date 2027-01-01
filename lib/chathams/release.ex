defmodule Chathams.Release do
  @moduledoc """
  Release tasks that run in the image without Mix.
  """

  require Logger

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

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    # Many platforms require SSL when connecting to the database
    Application.ensure_all_started(:ssl)
    Application.ensure_loaded(@app)
  end
end
