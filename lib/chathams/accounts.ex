defmodule Chathams.Accounts do
  @moduledoc """
  The Accounts context: staff records, the CSV import and the Directory import.

  A staff member is never deleted once history points at them. Deactivation is
  the way to retire a staff member.
  """

  import Ecto.Query, warn: false

  alias Chathams.Accounts.Staff
  alias Chathams.Directory.Entry
  alias Chathams.Repo

  @doc """
  Returns the list of staff, ordered by last name, with the full name filled.

  ## Examples

      iex> list_staff()
      [%Staff{}, ...]

  """
  @spec list_staff() :: [Staff.t()]
  def list_staff do
    Repo.all(
      from(s in Staff,
        order_by: [asc: s.last_name, asc: s.first_name],
        select: %{s | full_name: fragment("concat(?, ' ', ?)", s.first_name, s.last_name)}
      )
    )
  end

  @doc """
  Gets a single staff member.

  Raises `Ecto.NoResultsError` if the Staff does not exist.

  ## Examples

      iex> get_staff!("ABC1234")
      %Staff{}

      iex> get_staff!("NOPE234")
      ** (Ecto.NoResultsError)

  """
  @spec get_staff!(String.t()) :: Staff.t()
  def get_staff!(sid) when is_binary(sid), do: Repo.get!(Staff, sid)

  def get_staff!(_), do: raise(ArgumentError, message: "invalid sid supplied.")

  @doc """
  Finds the staff member a signed-in person is, by the identity Blank holds
  for them.

  A person is staff when their identity, trimmed and in capitals, equals a
  staff `sid`. No identity, or one that matches no sid, returns nil: that
  person is signed in but not set up as staff. A deactivated staff member is
  still staff here, so they can see the history and balance they keep.
  """
  @spec get_staff_by_identity(String.t() | nil) :: Staff.t() | nil
  def get_staff_by_identity(identity) when is_binary(identity) do
    case Staff.normalize_sid(identity) do
      "" -> nil
      sid -> Repo.get(Staff, sid)
    end
  end

  def get_staff_by_identity(nil), do: nil

  @doc """
  Creates a staff member.

  ## Examples

      iex> create_staff(%{sid: "abc1234", first_name: "Ada", last_name: "Lovelace"})
      {:ok, %Staff{sid: "ABC1234"}}

      iex> create_staff(%{sid: "bad"})
      {:error, %Ecto.Changeset{}}

  """
  @spec create_staff(map()) :: {:ok, Staff.t()} | {:error, Ecto.Changeset.t()}
  def create_staff(attrs) do
    %Staff{}
    |> Staff.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Updates a staff member.

  A changed sid is written to `staff.sid`; Postgres moves every related row
  with it because foreign keys to staff use `ON UPDATE CASCADE`.
  """
  @spec update_staff(Staff.t(), map()) :: {:ok, Staff.t()} | {:error, Ecto.Changeset.t()}
  def update_staff(%Staff{} = staff, attrs) do
    staff
    |> Staff.changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Deactivates a staff member, so they leave new printed sheets and get no
  reminders. Their history stays.
  """
  @spec deactivate_staff(Staff.t()) :: {:ok, Staff.t()} | {:error, Ecto.Changeset.t()}
  def deactivate_staff(%Staff{} = staff) do
    update_staff(staff, %{deactivated_at: DateTime.utc_now()})
  end

  @doc """
  Deletes a staff member only when nothing refers to them.

  The foreign keys from history tables use `ON DELETE RESTRICT`, so Postgres
  refuses the delete and this function reports `:has_history` instead. Use
  `deactivate_staff/1` for a staff member with history.
  """
  @spec delete_staff(Staff.t()) :: {:ok, Staff.t()} | {:error, :has_history}
  def delete_staff(%Staff{} = staff) do
    Repo.delete(staff)
  rescue
    error in Ecto.ConstraintError ->
      case error.type do
        :foreign_key -> {:error, :has_history}
        _ -> reraise error, __STACKTRACE__
      end
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking staff changes.
  """
  @spec change_staff(Staff.t(), map()) :: Ecto.Changeset.t()
  def change_staff(%Staff{} = staff, attrs \\ %{}) do
    Staff.changeset(staff, attrs)
  end

  @doc """
  Imports staff from CSV content with the headers `sid`, `first_name`,
  `last_name` and `email`.

  The import is all or nothing: an invalid row or a duplicate sid inserts no
  rows. The error is a list of `{line, changeset}` pairs, where the line is the
  line in the CSV file (the header is line 1).

  Raises `CSV.DecodeError` when the content is not valid CSV.
  """
  @spec import_staff_csv(String.t()) ::
          {:ok, [Staff.t()]} | {:error, [{pos_integer(), Ecto.Changeset.t()}]}
  def import_staff_csv(csv) when is_binary(csv) do
    with {:ok, rows} <- decode_csv(csv),
         {:ok, changesets} <- validate_rows(rows) do
      insert_rows(changesets)
    end
  end

  @doc """
  Imports several Directory entries at once.

  Each entry's sid, first name, last name and email are copied onto the staff
  record and the "not in Directory" mark is cleared. When a hand-created staff
  member already has that sid, that record is linked and updated instead of
  inserting a duplicate. An sid that is already in the Directory is skipped, so
  the caller can report it.

  Returns a summary with the new staff in `:imported`, the linked staff in
  `:linked`, the sids already in the Directory in `:skipped`, and any entries
  the staff validations refused as `{sid, changeset}` in `:errors`.
  """
  @type directory_import_summary :: %{
          imported: [Staff.t()],
          linked: [Staff.t()],
          skipped: [String.t()],
          errors: [{String.t(), Ecto.Changeset.t()}]
        }

  @spec import_directory_staff([Entry.t()]) :: directory_import_summary()
  def import_directory_staff(entries) when is_list(entries) do
    Enum.reduce(entries, %{imported: [], linked: [], skipped: [], errors: []}, &import_entry/2)
  end

  defp import_entry(%Entry{} = entry, summary) do
    sid = Staff.normalize_sid(entry.sid)

    attrs = %{
      sid: sid,
      first_name: entry.first_name,
      last_name: entry.last_name,
      email: entry.email,
      not_in_directory: false
    }

    case Repo.get(Staff, sid) do
      nil -> create_imported(attrs, summary)
      %Staff{not_in_directory: true} = staff -> link_imported(staff, attrs, summary)
      %Staff{} -> %{summary | skipped: summary.skipped ++ [sid]}
    end
  end

  defp create_imported(attrs, summary) do
    case create_staff(attrs) do
      {:ok, staff} -> %{summary | imported: summary.imported ++ [staff]}
      {:error, changeset} -> %{summary | errors: summary.errors ++ [{attrs.sid, changeset}]}
    end
  end

  defp link_imported(staff, attrs, summary) do
    # The Directory often has no mail attribute; keep the email the admin typed.
    attrs = if attrs.email in [nil, ""], do: Map.delete(attrs, :email), else: attrs

    case update_staff(staff, attrs) do
      {:ok, staff} -> %{summary | linked: summary.linked ++ [staff]}
      {:error, changeset} -> %{summary | errors: summary.errors ++ [{attrs.sid, changeset}]}
    end
  end

  defp decode_csv(csv) do
    rows =
      csv
      |> String.split(~r/\r?\n/)
      |> Enum.map(&(&1 <> "\n"))
      |> CSV.decode!(headers: true)
      |> Enum.with_index(2)
      |> Enum.reject(fn {row, _line} -> blank_row?(row) end)
      |> Enum.map(fn {row, line} -> {line, row} end)

    {:ok, rows}
  end

  defp blank_row?(row), do: Enum.all?(row, fn {_key, value} -> value in [nil, ""] end)

  defp validate_rows(rows) do
    changesets = Enum.map(rows, fn {line, attrs} -> {line, Staff.changeset(%Staff{}, attrs)} end)

    case Enum.reject(changesets, fn {_line, changeset} -> changeset.valid? end) do
      [] -> {:ok, changesets}
      invalid -> {:error, invalid}
    end
  end

  defp insert_rows(changesets) do
    {multi, lines} =
      changesets
      |> Enum.with_index()
      |> Enum.reduce({Ecto.Multi.new(), %{}}, fn {{line, changeset}, index}, {multi, lines} ->
        {Ecto.Multi.insert(multi, index, changeset), Map.put(lines, index, line)}
      end)

    case Repo.transaction(multi) do
      {:ok, inserted} ->
        staff =
          inserted
          |> Enum.sort_by(fn {index, _staff} -> index end)
          |> Enum.map(fn {_index, staff} -> staff end)

        {:ok, staff}

      {:error, index, changeset, _changes} ->
        {:error, [{Map.fetch!(lines, index), changeset}]}
    end
  end
end
