defmodule Chathams.SheetTest do
  use ExUnit.Case, async: true

  alias Chathams.Accounts.Staff
  alias Chathams.Sheet

  test "orders staff by last name and puts eight rows on a page" do
    staff = [
      staff("ZZZTOP1", "Zoe", "Adams"),
      staff("AAABOT1", "Ada", "Adams"),
      staff("MIDDL01", "Mia", "Brown"),
      staff("LOWL01", "Lee", "Clark"),
      staff("DEE01", "Dee", "Davis"),
      staff("EVE01", "Eve", "Evans"),
      staff("FAY01", "Fay", "Foster"),
      staff("GUS01", "Gus", "Green"),
      staff("HAL01", "Hal", "Hill")
    ]

    [first, second] = Sheet.pages(staff)

    assert Enum.map(first, & &1.staff.sid) == [
             "AAABOT1",
             "ZZZTOP1",
             "MIDDL01",
             "LOWL01",
             "DEE01",
             "EVE01",
             "FAY01",
             "GUS01"
           ]

    assert length(first) == 8
    assert length(second) == 8
    assert List.first(second).staff.sid == "HAL01"
  end

  test "orders staff without regard to case or accents" do
    staff = [
      staff("ZUL01", "Zed", "Zulu"),
      staff("OST01", "Ole", "Østergaard"),
      staff("DES01", "Ana", "de Silva"),
      staff("ELA01", "Zoe", "Élan"),
      staff("ELA02", "Émile", "Elan"),
      staff("EVE01", "Eve", "Evans"),
      staff("DAV01", "Dee", "Davis")
    ]

    assert printed_sids(staff) == ~w(DAV01 DES01 ELA02 ELA01 EVE01 OST01 ZUL01)
  end

  test "orders staff with equal names by sid, whatever order they arrive in" do
    staff = [
      staff("SAM03", "Sam", "Lee"),
      staff("SAM01", "sam", "LEE"),
      staff("SAM02", "Sám", "Lee")
    ]

    assert printed_sids(staff) == ~w(SAM01 SAM02 SAM03)
    assert printed_sids(Enum.reverse(staff)) == ~w(SAM01 SAM02 SAM03)
  end

  test "fills the last staff page with blank rows" do
    staff = [staff("ONE01", "One", "Person"), staff("TWO01", "Two", "Person")]

    [page] = Sheet.pages(staff)

    assert length(page) == 8
    assert Enum.map(Enum.take(page, 2), & &1.kind) == [:staff, :staff]
    assert Enum.all?(Enum.drop(page, 2), &(&1.kind == :blank))
  end

  test "puts the requested extra blank sheets after the staff pages" do
    staff = for n <- 1..8, do: staff("TST#{n}00", "First#{n}", "Last#{n}")

    pages = Sheet.pages(staff, extra_blank_sheets: 3)

    assert length(pages) == 4
    assert Enum.all?(List.last(pages), &(&1.kind == :blank))
    assert Enum.all?(Enum.drop(pages, 1), fn page -> Enum.all?(page, &(&1.kind == :blank)) end)
  end

  test "leaves out deactivated staff" do
    staff = [
      staff("ACT01", "Active", "Person"),
      staff("DEA01", "Deactivated", "Person", ~U[2026-01-01 00:00:00Z])
    ]

    [page] = Sheet.pages(staff)

    assert Enum.map(Enum.filter(page, &(&1.kind == :staff)), & &1.staff.sid) == ["ACT01"]
  end

  test "prints only blank sheets when there are no staff" do
    assert Sheet.pages([], extra_blank_sheets: 2) |> length() == 2
    assert Sheet.pages([]) == []
  end

  defp printed_sids(staff) do
    for %{kind: :staff, staff: staff} <- staff |> Sheet.pages() |> List.flatten(), do: staff.sid
  end

  defp staff(sid, first_name, last_name, deactivated_at \\ nil) do
    %Staff{
      sid: sid,
      first_name: first_name,
      last_name: last_name,
      full_name: "#{first_name} #{last_name}",
      deactivated_at: deactivated_at
    }
  end
end
