defmodule Chathams.Sheet do
  @moduledoc """
  Builds the pages of a printed ledger sheet run.

  Every page holds eight rows. Staff are ordered by last name without regard to
  case or accents, the last staff page is filled up with blank rows, and the
  admin can add blank sheets after the staff pages.
  """

  alias Chathams.Accounts.Staff
  alias Chathams.Sheet.Template

  @type row :: %{kind: :staff, staff: Staff.t()} | %{kind: :blank}
  @type page :: [row()]

  # Letters that Unicode does not split into a base letter and an accent.
  @base_letters %{
    "æ" => "ae",
    "đ" => "d",
    "ð" => "d",
    "ı" => "i",
    "ł" => "l",
    "ø" => "o",
    "œ" => "oe",
    "ß" => "ss",
    "þ" => "th"
  }

  @doc """
  Builds the pages for the staff to print.

  Staff with a deactivation date are left out. `:extra_blank_sheets` sets how
  many blank sheets follow the staff pages.
  """
  @spec pages([Staff.t()], keyword()) :: [page()]
  def pages(staff, opts \\ []) do
    extra = Keyword.get(opts, :extra_blank_sheets, 0)

    unless is_integer(extra) and extra >= 0 do
      raise ArgumentError, "extra_blank_sheets must be a non-negative integer"
    end

    staff_pages =
      staff
      |> Enum.reject(& &1.deactivated_at)
      |> Enum.sort_by(&{sort_name(&1.last_name), sort_name(&1.first_name), &1.sid})
      |> Enum.chunk_every(Template.rows_per_page())
      |> Enum.map(&fill_page/1)

    staff_pages ++ List.duplicate(blank_page(), extra)
  end

  @doc "One page of blank rows."
  @spec blank_page() :: page()
  def blank_page do
    List.duplicate(%{kind: :blank}, Template.rows_per_page())
  end

  defp sort_name(name) do
    name
    |> String.downcase()
    |> String.normalize(:nfd)
    |> String.replace(~r/\p{Mn}/u, "")
    |> String.replace(Map.keys(@base_letters), &Map.fetch!(@base_letters, &1))
  end

  defp fill_page(rows) do
    rows = Enum.map(rows, &%{kind: :staff, staff: &1})
    rows ++ List.duplicate(%{kind: :blank}, Template.rows_per_page() - length(rows))
  end
end
