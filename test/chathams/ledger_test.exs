defmodule Chathams.LedgerTest.PartlyUnavailableDirectory do
  @behaviour Chathams.Directory

  alias Chathams.Directory.InMemory

  @impl true
  defdelegate search(query), to: InMemory

  @impl true
  def lookup("ABU0001" = sid), do: InMemory.lookup(sid)
  def lookup(_sid), do: {:error, :unavailable}
end

defmodule Chathams.LedgerTest.RecordingDirectory do
  @behaviour Chathams.Directory

  alias Chathams.Directory.InMemory

  @impl true
  defdelegate search(query), to: InMemory

  @impl true
  def lookup(sid) do
    send(self(), {:directory_lookup, sid, Chathams.Repo.in_transaction?()})
    InMemory.lookup(sid)
  end
end

defmodule Chathams.LedgerTest.UnavailableDirectory do
  @behaviour Chathams.Directory

  alias Chathams.Directory.InMemory

  @impl true
  defdelegate search(query), to: InMemory

  @impl true
  def lookup(sid) do
    send(self(), {:directory_lookup, sid, Chathams.Repo.in_transaction?()})
    {:error, :unavailable}
  end
end

defmodule Chathams.LedgerTest do
  # Not async: the Directory test adapter is a named process and the DB sandbox
  # is shared.
  use Chathams.DataCase, async: false

  import Chathams.AccountsFixtures
  import Chathams.DirectoryFixtures
  import Chathams.ScansFixtures

  alias Blank.Audit
  alias Blank.Audit.AuditLog
  alias Chathams.Accounts
  alias Chathams.Ledger
  alias Chathams.Ledger.{CashPaidBoxRead, Flag, Payment, Purchase}
  alias Chathams.Scan.{BoxRead, CellRead, PageRead, RowRead}
  alias Chathams.Scans
  alias Chathams.Scans.{Page, Scan}
  alias Ecto.Adapters.SQL.Sandbox

  setup do
    start_supervised!(Chathams.Directory.InMemory)
    :ok
  end

  describe "ingest_scan/1" do
    test "writes a row, a purchase and a cash paid box read, and skips an empty box" do
      staff = staff_fixture()

      reads = [
        page(1, [
          present_row(1, staff.sid,
            boxes: [
              price_box(1, "2.50", score: 0.4),
              price_box(2, nil),
              cash_box(1, "5.00", score: 0.4)
            ]
          )
        ])
      ]

      scan = scan_with(reads)
      assert {:ok, ingested} = Ledger.ingest_scan(scan)
      assert ingested.status == "in_review"

      flags = Ledger.list_flags(ingested)
      assert Enum.all?(flags, &(&1.kind == :low_score_amount))

      assert Enum.any?(flags, fn flag ->
               match?(
                 %Flag{
                   kind: :low_score_amount,
                   box: %Purchase{number: 1},
                   read_value: %Decimal{}
                 },
                 flag
               )
             end)

      assert Enum.any?(flags, fn flag ->
               match?(
                 %Flag{
                   kind: :low_score_amount,
                   box: %CashPaidBoxRead{number: 1},
                   read_value: %Decimal{}
                 },
                 flag
               )
             end)

      refute Enum.any?(flags, &match?(%Flag{box: %Purchase{number: 2}}, &1))
    end

    test "keeps an inked box with no amount for review and creates nothing for an empty box" do
      staff = staff_fixture()

      reads = [
        page(1, [
          printed_row(1, staff.sid,
            boxes: [
              price_box(1, nil, crop: <<1, 2, 3>>),
              price_box(2, nil),
              cash_box(1, nil)
            ]
          )
        ])
      ]

      assert {:ok, scan} = Ledger.ingest_scan(scan_with(reads))

      assert [%{rows: [%{boxes: [price]}]}] = Ledger.list_review_pages(scan)
      assert %Purchase{number: 1, review_state: "unreadable", read_amount: nil} = price
      refute Repo.get_by(Purchase, row_id: price.row_id, number: 2)
      refute Repo.get_by(CashPaidBoxRead, row_id: price.row_id, number: 1)
      assert {:ok, _crop} = Scans.price_box_crop(scan, 1, 1, 1)

      assert [%Flag{kind: :low_score_amount, box: %Purchase{id: id}}] = Ledger.list_flags(scan)
      assert id == price.id
      assert {:error, %Ecto.Changeset{}} = Ledger.confirm_box(scan, price)
      assert {:error, {:blocked, [_ | _]}} = Ledger.post_scan(scan)
    end

    test "matches a confident printed row and a confident blank row to staff" do
      staff = staff_fixture()

      reads = [
        page(1, [
          printed_row(1, staff.sid, boxes: [price_box(1, "1.00")]),
          present_row(2, staff.sid, boxes: [price_box(1, "2.00")])
        ])
      ]

      assert {:ok, scan} = Ledger.ingest_scan(scan_with(reads))

      assert Ledger.list_flags(scan) == []
    end

    test "imports a confident blank row from the Directory" do
      entry = entry_fixture()

      reads = [
        page(1, [present_row(1, entry.sid, boxes: [price_box(1, "2.00")])])
      ]

      assert {:ok, scan} = Ledger.ingest_scan(scan_with(reads))
      assert Ledger.list_flags(scan) == []

      staff = Accounts.get_staff!(entry.sid)
      assert staff.first_name == entry.first_name
      assert staff.email == entry.email
      refute staff.not_in_directory
    end

    test "leaves a handwritten sid for review when a staff member has a look-alike sid" do
      for {read, written} <- [
            {"ABU0001", "ABV0001"},
            {"A600001", "AB00001"},
            {"AC20001", "ACZ0001"}
          ] do
        staff_fixture(%{sid: read})
        staff_fixture(%{sid: written})
        reads = [page(1, [present_row(1, read, boxes: [price_box(1, "2.00")])])]

        assert {:ok, scan} = Ledger.ingest_scan(scan_with(reads))
        assert [%Flag{kind: :handwritten_sid, read_value: ^read}] = Ledger.list_flags(scan)

        assert read |> Ledger.find_row_owners() |> Enum.map(& &1.sid) |> Enum.sort() ==
                 Enum.sort([read, written])
      end
    end

    test "leaves a handwritten sid for review when the Directory has a look-alike sid" do
      entry_fixture(%{sid: "ABU0001"})
      entry_fixture(%{sid: "ABV0001"})
      reads = [page(1, [present_row(1, "ABU0001", boxes: [price_box(1, "2.00")])])]

      assert {:ok, scan} = Ledger.ingest_scan(scan_with(reads))
      assert [%Flag{kind: :handwritten_sid}] = Ledger.list_flags(scan)
      assert ["ABU0001", "ABV0001"] = Enum.map(Ledger.find_row_owners("ABU0001"), & &1.sid)
    end

    test "leaves a staff member's handwritten sid for review when only the Directory has a look-alike" do
      staff_fixture(%{sid: "ABU0001"})
      entry_fixture(%{sid: "ABV0001"})
      reads = [page(1, [present_row(1, "ABU0001", boxes: [price_box(1, "2.00")])])]

      assert {:ok, scan} = Ledger.ingest_scan(scan_with(reads))
      assert [%Flag{kind: :handwritten_sid}] = Ledger.list_flags(scan)
      assert ["ABU0001", "ABV0001"] = Enum.map(Ledger.find_row_owners("ABU0001"), & &1.sid)
    end

    test "leaves a handwritten sid for review when two characters may be misread" do
      staff_fixture(%{sid: "UU10001"})
      staff_fixture(%{sid: "VV10001"})
      reads = [page(1, [present_row(1, "UU10001", boxes: [price_box(1, "2.00")])])]

      assert {:ok, scan} = Ledger.ingest_scan(scan_with(reads))
      assert [%Flag{kind: :handwritten_sid}] = Ledger.list_flags(scan)
    end

    test "leaves a handwritten sid for review when a look-alike lookup fails" do
      config = Application.fetch_env!(:chathams, Chathams.Directory)
      on_exit(fn -> Application.put_env(:chathams, Chathams.Directory, config) end)

      Application.put_env(
        :chathams,
        Chathams.Directory,
        Keyword.put(config, :adapter, Chathams.LedgerTest.PartlyUnavailableDirectory)
      )

      entry_fixture(%{sid: "ABU0001"})
      reads = [page(1, [present_row(1, "ABU0001", boxes: [price_box(1, "2.00")])])]

      assert {:ok, scan} = Ledger.ingest_scan(scan_with(reads))
      assert [%Flag{kind: :handwritten_sid}] = Ledger.list_flags(scan)
    end

    test "stops Directory lookups after the first failure and leaves the remaining rows for review" do
      use_directory_adapter(Chathams.LedgerTest.UnavailableDirectory)

      reads = [
        page(1, [
          present_row(1, "ABU0001", boxes: [price_box(1, "2.00")]),
          present_row(2, "CDU0002", boxes: [price_box(1, "3.00")]),
          present_row(3, "EFU0003", boxes: [price_box(1, "4.00")])
        ])
      ]

      assert {:ok, scan} = Ledger.ingest_scan(scan_with(reads))
      assert_receive {:directory_lookup, "ABV0001", false}
      refute_receive {:directory_lookup, _sid, _in_transaction?}, 0

      assert [
               %Flag{kind: :handwritten_sid, read_value: "ABU0001"},
               %Flag{kind: :handwritten_sid, read_value: "CDU0002"},
               %Flag{kind: :handwritten_sid, read_value: "EFU0003"}
             ] = Ledger.list_flags(scan)
    end

    test "looks each distinct Directory sid up once per scan" do
      use_directory_adapter(Chathams.LedgerTest.RecordingDirectory)

      reads = [
        page(1, [
          present_row(1, "ABU0001", boxes: [price_box(1, "2.00")]),
          present_row(2, "ABU0001", boxes: [price_box(1, "3.00")])
        ])
      ]

      assert {:ok, _scan} = Ledger.ingest_scan(scan_with(reads))

      assert directory_lookups() == [
               {"ABV0001", false},
               {"ABU0001", false}
             ]
    end

    test "resolves Directory lookups before opening the ingest transaction" do
      use_directory_adapter(Chathams.LedgerTest.RecordingDirectory)
      entry_fixture(%{sid: "ABU0001"})
      scan = scan_fixture(%{status: "reading"})

      :ok =
        Scans.record_reading(scan, [
          page(1, [present_row(1, "ABU0001", boxes: [price_box(1, "2.00")])])
        ])

      assert lookups_outside_transaction?()

      scan = Scans.get_scan_with_pages!(scan.id)
      forget_ingest!(scan.id)

      assert :ok = Ledger.ensure_ingested(scan)
      assert lookups_outside_transaction?()

      forget_ingest!(scan.id)

      assert {:ok, _scan} = Ledger.ingest_scan(scan)
      assert lookups_outside_transaction?()

      forget_ingest!(scan.id)

      assert {:ok, _posted} = Ledger.post_scan(scan)
      assert lookups_outside_transaction?()
    end

    test "matches a handwritten sid whose look-alike belongs to nobody" do
      staff_fixture(%{sid: "A600002"})
      reads = [page(1, [present_row(1, "A600002", boxes: [price_box(1, "2.00")])])]

      assert {:ok, scan} = Ledger.ingest_scan(scan_with(reads))
      assert Ledger.list_flags(scan) == []
    end

    test "leaves a low-confidence handwritten sid as a flag" do
      reads = [
        page(1, [
          present_row(1, "ZZZ9999",
            cells: cells("ZZZ9999", 0.4),
            boxes: [price_box(1, "2.00")]
          )
        ])
      ]

      assert {:ok, scan} = Ledger.ingest_scan(scan_with(reads))

      assert [%Flag{kind: :handwritten_sid, read_value: "ZZZ9999", score: 0.4}] =
               Ledger.list_flags(scan)
    end

    test "flags a printed row whose QR code did not read" do
      reads = [page(1, [printed_row(1, "???????", boxes: [price_box(1, "2.00")])])]

      assert {:ok, scan} = Ledger.ingest_scan(scan_with(reads))

      assert [%Flag{kind: :handwritten_sid, read_value: "???????"}] = Ledger.list_flags(scan)
    end

    test "keeps a box whose read cannot be stored as unreadable so the admin can decide it" do
      staff = staff_fixture()

      reads = [
        page(1, [
          printed_row(1, staff.sid,
            boxes: [
              price_box(1, nil, characters: [%{char: "7", score: 0.4, x_px: 0}]),
              cash_box(1, "100000000")
            ]
          )
        ])
      ]

      assert {:ok, scan} = Ledger.ingest_scan(scan_with(reads))

      assert [%{rows: [%{boxes: boxes}]}] = Ledger.list_review_pages(scan)
      price = Enum.find(boxes, &match?(%Purchase{}, &1))
      cash = Enum.find(boxes, &match?(%CashPaidBoxRead{}, &1))

      assert price.review_state == "unreadable"
      assert price.read_amount == nil
      assert cash.review_state == "unreadable"
      assert cash.read_amount == nil

      assert [
               %Flag{kind: :low_score_amount},
               %Flag{kind: :low_score_amount}
             ] = Ledger.list_flags(scan)

      assert {:ok, _saved} = Ledger.save_box_amount(scan, price, "7.00")
      assert {:ok, _empty} = Ledger.mark_box_empty(scan, cash)
      assert Ledger.list_flags(scan) == []

      assert {:ok, %Scan{status: "posted"}} = Ledger.post_scan(scan)
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("7.00"))
    end
  end

  describe "list_flags/1" do
    test "returns one list in the spec order, page flags first" do
      staff = staff_fixture()

      reads = [
        page(1, [], status: :missing_markers),
        page(2, [
          printed_row(1, staff.sid,
            boxes: [
              price_box(1, "1.00", score: 0.5),
              price_box(2, "2.00", score: 0.95, cuts: [10])
            ]
          ),
          present_row(2, "ZZZ9999",
            cells: cells("ZZZ9999", 0.4),
            boxes: [price_box(1, "3.00")]
          )
        ])
      ]

      assert {:ok, scan} = Ledger.ingest_scan(scan_with(reads))

      assert Enum.map(Ledger.list_flags(scan), & &1.kind) == [
               :page_flag,
               :low_score_amount,
               :cut_split_box,
               :handwritten_sid
             ]
    end

    test "orders low-score reads worst first" do
      staff = staff_fixture()

      reads = [
        page(1, [
          printed_row(1, staff.sid,
            boxes: [
              price_box(1, "1.00", score: 0.8),
              price_box(2, "2.00", score: 0.5)
            ]
          )
        ])
      ]

      assert {:ok, scan} = Ledger.ingest_scan(scan_with(reads))

      assert [%Flag{box: %Purchase{number: 2}}, %Flag{box: %Purchase{number: 1}}] =
               Ledger.list_flags(scan)
    end

    test "flags a page that matches an earlier page and closes on a decision" do
      staff = staff_fixture()

      reads = [
        page(1, [
          printed_row(1, staff.sid,
            boxes: [
              price_box(1, "1.00"),
              price_box(2, "2.00"),
              price_box(3, "3.00")
            ]
          )
        ])
      ]

      first = scan_with(reads, %{original_file_name: "first.pdf"})
      assert {:ok, _first} = Ledger.ingest_scan(first)

      second = scan_with(reads, %{original_file_name: "second.pdf"})
      assert {:ok, second} = Ledger.ingest_scan(second)

      assert [%Flag{kind: :duplicate_page, duplicate: duplicate}] = Ledger.list_flags(second)
      assert duplicate.match_share == 100

      assert {:ok, _} = Ledger.decide_duplicate(second, duplicate, :keep)
      assert Ledger.list_flags(second) == []
    end
  end

  describe "duplicate detection" do
    test "flags a page that matches an earlier page in the same scan" do
      staff = staff_fixture()
      row = printed_row(1, staff.sid, boxes: three_price_boxes())

      assert {:ok, scan} = Ledger.ingest_scan(scan_with([page(1, [row]), page(2, [row])]))

      assert [%Flag{kind: :duplicate_page, page: page, duplicate: duplicate}] =
               Ledger.list_flags(scan)

      assert page.number == 2
      assert duplicate.match_share == 100
      assert matching_page_number(scan, duplicate) == 1
    end

    test "does not flag an earlier page with fewer filled boxes than the minimum" do
      staff = staff_fixture()

      reads = [
        page(1, [
          printed_row(1, staff.sid, boxes: [price_box(1, "1.00"), price_box(2, "2.00")])
        ])
      ]

      assert {:ok, _first} = Ledger.ingest_scan(scan_with(reads, %{original_file_name: "a.pdf"}))

      assert {:ok, second} =
               Ledger.ingest_scan(scan_with(reads, %{original_file_name: "b.pdf"}))

      assert Ledger.list_flags(second) == []
    end

    test "flags at the match share and not below it" do
      staff = staff_fixture()

      five_boxes = [
        price_box(1, "1.00"),
        price_box(2, "2.00"),
        price_box(3, "3.00"),
        price_box(4, "4.00"),
        price_box(5, "5.00")
      ]

      five = page(1, [printed_row(1, staff.sid, boxes: five_boxes)])
      four = page(1, [printed_row(1, staff.sid, boxes: Enum.take(five_boxes, 4))])
      three = page(1, [printed_row(1, staff.sid, boxes: Enum.take(five_boxes, 3))])

      assert {:ok, _} = Ledger.ingest_scan(scan_with([five], %{original_file_name: "five.pdf"}))

      assert {:ok, at_share} =
               Ledger.ingest_scan(scan_with([four], %{original_file_name: "four.pdf"}))

      assert [%Flag{kind: :duplicate_page, duplicate: duplicate}] =
               Ledger.list_flags(at_share)

      assert duplicate.match_share == 80

      assert {:ok, below_share} =
               Ledger.ingest_scan(scan_with([three], %{original_file_name: "three.pdf"}))

      assert Ledger.list_flags(below_share) == []
    end

    test "includes cash paid boxes in the fingerprint" do
      staff = staff_fixture()

      reads = [
        page(1, [
          printed_row(1, staff.sid,
            boxes: [price_box(1, "1.00"), cash_box(1, "2.00"), cash_box(2, "3.00")]
          )
        ])
      ]

      assert {:ok, _} = Ledger.ingest_scan(scan_with(reads, %{original_file_name: "a.pdf"}))

      assert {:ok, second} =
               Ledger.ingest_scan(scan_with(reads, %{original_file_name: "b.pdf"}))

      assert [%Flag{kind: :duplicate_page, duplicate: %{match_share: 100}}] =
               Ledger.list_flags(second)
    end

    test "compares a posted page by its confirmed amount" do
      staff = staff_fixture()

      first_reads = [
        page(1, [
          printed_row(1, staff.sid,
            boxes: [
              price_box(1, "1.00", score: 0.4),
              price_box(2, "2.00"),
              price_box(3, "3.00")
            ]
          )
        ])
      ]

      assert {:ok, first} = Ledger.ingest_scan(scan_with(first_reads))
      assert [%Flag{box: box}] = Ledger.list_flags(first)
      assert {:ok, _box} = Ledger.save_box_amount(first, box, "9.00")
      assert {:ok, _posted} = Ledger.post_scan(first)

      wrong = [
        page(1, [
          printed_row(1, staff.sid,
            boxes: [price_box(1, "1.00"), price_box(2, "2.00"), price_box(3, "3.00")]
          )
        ])
      ]

      assert {:ok, no_match} =
               Ledger.ingest_scan(scan_with(wrong, %{original_file_name: "wrong.pdf"}))

      assert Ledger.list_flags(no_match) == []

      right = [
        page(1, [
          printed_row(1, staff.sid,
            boxes: [price_box(1, "9.00"), price_box(2, "2.00"), price_box(3, "3.00")]
          )
        ])
      ]

      assert {:ok, match} =
               Ledger.ingest_scan(scan_with(right, %{original_file_name: "right.pdf"}))

      assert [%Flag{kind: :duplicate_page, duplicate: duplicate}] = Ledger.list_flags(match)
      assert duplicate.match_share == 100
      assert matching_page_number(match, duplicate) == 1
    end

    test "kept duplicate pages both count in the balance" do
      staff = staff_fixture()
      reads = [page(1, [printed_row(1, staff.sid, boxes: three_price_boxes())])]

      assert {:ok, first} = Ledger.ingest_scan(scan_with(reads, %{original_file_name: "a.pdf"}))
      assert {:ok, second} = Ledger.ingest_scan(scan_with(reads, %{original_file_name: "b.pdf"}))

      assert [%Flag{duplicate: duplicate}] = Ledger.list_flags(second)
      assert {:ok, _} = Ledger.decide_duplicate(second, duplicate, :keep)

      assert {:ok, _} = Ledger.post_scan(first)
      assert {:ok, _} = Ledger.post_scan(second)

      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("12.00"))
    end

    test "excluding a duplicate page closes the flag and drops it from the balance" do
      staff = staff_fixture()
      reads = [page(1, [printed_row(1, staff.sid, boxes: three_price_boxes())])]

      assert {:ok, first} = Ledger.ingest_scan(scan_with(reads, %{original_file_name: "a.pdf"}))
      assert {:ok, second} = Ledger.ingest_scan(scan_with(reads, %{original_file_name: "b.pdf"}))

      assert [%Flag{duplicate: duplicate, page: page}] = Ledger.list_flags(second)
      assert {:ok, _} = Ledger.decide_duplicate(second, duplicate, :exclude)

      assert Ledger.list_flags(second) == []
      excluded = Enum.find(Scans.get_scan_with_pages!(second.id).pages, &(&1.id == page.id))
      assert excluded.excluded_at
      assert excluded.exclusion_reason == "duplicate"

      assert {:ok, _} = Ledger.post_scan(first)
      assert {:ok, _} = Ledger.post_scan(second)

      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("6.00"))
    end

    test "records the acting admin when a duplicate page is excluded" do
      staff = staff_fixture()
      reads = [page(1, [printed_row(1, staff.sid, boxes: three_price_boxes())])]

      assert {:ok, _first} = Ledger.ingest_scan(scan_with(reads, %{original_file_name: "a.pdf"}))
      assert {:ok, second} = Ledger.ingest_scan(scan_with(reads, %{original_file_name: "b.pdf"}))

      assert [%Flag{duplicate: duplicate, page: page}] = Ledger.list_flags(second)
      actor = admin_context()

      assert {:ok, _} =
               Ledger.decide_duplicate(second, duplicate, :exclude, audit_context: actor)

      excluded = Repo.get!(Chathams.Scans.Page, page.id)
      assert excluded.excluded_by_id == actor.user_id

      assert [log] = Audit.list_all(where: [action: "app.page_excluded"])
      assert log.user_id == actor.user_id
      assert log.params["page_id"] == page.id
    end

    test "marks each earlier box as matching, differing or missing on this page" do
      staff = staff_fixture()

      earlier = [
        page(1, [
          printed_row(1, staff.sid,
            boxes: [
              price_box(1, "1.00"),
              price_box(2, "2.00"),
              price_box(3, "3.00"),
              price_box(4, "4.00"),
              price_box(5, "5.00")
            ]
          )
        ])
      ]

      assert {:ok, _} =
               Ledger.ingest_scan(scan_with(earlier, %{original_file_name: "earlier.pdf"}))

      differing = [
        page(1, [
          printed_row(1, staff.sid,
            boxes: [
              price_box(1, "1.00"),
              price_box(2, "2.00"),
              price_box(3, "3.00"),
              price_box(4, "4.00"),
              price_box(5, "9.00")
            ]
          )
        ])
      ]

      assert {:ok, scan} =
               Ledger.ingest_scan(scan_with(differing, %{original_file_name: "differing.pdf"}))

      assert [%Flag{duplicate: duplicate}] = Ledger.list_flags(scan)

      comparison = Ledger.duplicate_comparison(duplicate)

      assert comparison.match_share == 80
      assert comparison.sample_count == 5
      assert comparison.matched == 4
      assert comparison.matching_page.number == 1
      assert comparison.page.number == 1

      assert comparison.earlier_marks == %{
               {1, :price_box, 1} => :match,
               {1, :price_box, 2} => :match,
               {1, :price_box, 3} => :match,
               {1, :price_box, 4} => :match,
               {1, :price_box, 5} => :differs
             }

      assert comparison.current_marks == %{
               {1, :price_box, 1} => :match,
               {1, :price_box, 2} => :match,
               {1, :price_box, 3} => :match,
               {1, :price_box, 4} => :match,
               {1, :price_box, 5} => :differs
             }

      shorter = [
        page(1, [
          printed_row(1, staff.sid,
            boxes: [
              price_box(1, "1.00"),
              price_box(2, "2.00"),
              price_box(3, "3.00"),
              price_box(4, "4.00")
            ]
          )
        ])
      ]

      assert {:ok, shorter_scan} =
               Ledger.ingest_scan(scan_with(shorter, %{original_file_name: "shorter.pdf"}))

      assert [%Flag{duplicate: shorter_duplicate} | _] = Ledger.list_flags(shorter_scan)

      assert Ledger.duplicate_comparison(shorter_duplicate).earlier_marks[{1, :price_box, 5}] ==
               :missing
    end
  end

  describe "box decisions" do
    test "confirm, save, empty and unreadable" do
      staff = staff_fixture()

      reads = [
        page(1, [
          printed_row(1, staff.sid, boxes: [price_box(1, "2.50", score: 0.4)])
        ])
      ]

      assert {:ok, scan} = Ledger.ingest_scan(scan_with(reads))
      assert [%Flag{box: box}] = Ledger.list_flags(scan)

      assert {:ok, %Purchase{} = box} = Ledger.confirm_box(scan, box)
      assert Decimal.equal?(box.amount, Decimal.new("2.50"))
      assert Ledger.list_flags(scan) == []

      assert {:ok, %Purchase{} = box} = Ledger.save_box_amount(scan, box, "4.30")
      assert Decimal.equal?(box.amount, Decimal.new("4.30"))

      assert {:error, %Ecto.Changeset{}} = Ledger.save_box_amount(scan, box, "nope")
      assert {:error, %Ecto.Changeset{}} = Ledger.save_box_amount(scan, box, "-1.00")
      assert {:error, %Ecto.Changeset{}} = Ledger.save_box_amount(scan, box, "")

      for amount <- ["100000000", "1.234", "0.004", "NaN", "Infinity", "-Infinity"] do
        assert {:error, %Ecto.Changeset{errors: errors}} =
                 Ledger.save_box_amount(scan, box, amount)

        assert Keyword.has_key?(errors, :amount)
      end

      assert {:ok, %Purchase{review_state: "unreadable"}} =
               Ledger.mark_box_unreadable(scan, box)

      assert [_flag] = Ledger.list_flags(scan)

      assert {:ok, %Purchase{review_state: "empty", amount: nil}} =
               Ledger.mark_box_empty(scan, box)

      assert Ledger.list_flags(scan) == []
    end
  end

  describe "row decisions" do
    test "matches a row to an existing staff member by sid" do
      staff = staff_fixture()

      reads = [
        page(1, [printed_row(1, "ZZZ9999", boxes: [price_box(1, "2.00")])])
      ]

      assert {:ok, scan} = Ledger.ingest_scan(scan_with(reads))
      assert [%Flag{row: row}] = Ledger.list_flags(scan)

      assert {:ok, matched} = Ledger.match_row(scan, row, String.downcase(staff.sid))
      assert matched.staff_sid == staff.sid
      assert Ledger.list_flags(scan) == []
    end

    test "imports the chosen Directory entry and clears its mark" do
      entry = entry_fixture()

      reads = [
        page(1, [printed_row(1, "ZZZ9999", boxes: [price_box(1, "2.00")])])
      ]

      assert {:ok, scan} = Ledger.ingest_scan(scan_with(reads))
      assert [%Flag{row: row}] = Ledger.list_flags(scan)

      assert {:ok, matched} = Ledger.import_row_from_directory(scan, row, entry)
      assert matched.staff_sid == entry.sid
      assert matched.sid == entry.sid
      refute Accounts.get_staff!(entry.sid).not_in_directory
      assert Ledger.list_flags(scan) == []
    end

    test "creates a staff member not in the Directory from a blank row" do
      reads = [
        page(1, [
          present_row(1, "NEW0001", cells: cells("NEW0001", 0.4), boxes: [price_box(1, "2.00")])
        ])
      ]

      assert {:ok, scan} = Ledger.ingest_scan(scan_with(reads))
      assert [%Flag{row: row}] = Ledger.list_flags(scan)

      assert {:ok, matched} =
               Ledger.create_staff_for_row(scan, row, %{
                 sid: "NEW0002",
                 first_name: "Ada",
                 last_name: "Lovelace"
               })

      assert matched.staff_sid == "NEW0002"
      assert matched.sid == "NEW0002"
      assert Accounts.get_staff!("NEW0002").not_in_directory
      assert Ledger.list_flags(scan) == []
    end

    test "leaves a row with no filled boxes alone" do
      reads = [page(1, [printed_row(1, "???????", boxes: [])])]

      assert {:ok, scan} = Ledger.ingest_scan(scan_with(reads))
      assert Ledger.list_flags(scan) == []

      [row] =
        Repo.all(
          from(r in Chathams.Ledger.Row,
            where: r.page_id == ^hd(Scans.get_scan_with_pages!(scan.id).pages).id
          )
        )

      assert {:ok, unchanged} = Ledger.match_row(scan, row, "NOPE999")
      assert unchanged.staff_sid == nil
    end
  end

  describe "page exclusions" do
    test "requires a note for other, hides the page flags and includes again" do
      reads = [page(1, [printed_row(1, "???????", boxes: [price_box(1, "2.00")])])]
      assert {:ok, scan} = Ledger.ingest_scan(scan_with(reads))
      page = hd(Scans.get_scan_with_pages!(scan.id).pages)

      assert {:error, :note_required} = Ledger.exclude_page(scan, page, :other)
      assert [_flag] = Ledger.list_flags(scan)

      assert {:ok, excluded} = Ledger.exclude_page(scan, page, :other, note: "torn page")
      assert excluded.excluded_at
      assert excluded.exclusion_reason == "other"
      assert excluded.exclusion_note == "torn page"
      assert Ledger.list_flags(scan) == []

      assert {:ok, included} = Ledger.include_page(scan, excluded)
      assert included.excluded_at == nil
      assert [_flag] = Ledger.list_flags(scan)
    end
  end

  describe "including a page after Post" do
    test "writes the cash payments the page owes" do
      staff = staff_fixture()

      reads = [
        page(1, [
          printed_row(1, staff.sid, boxes: [price_box(1, "10.00"), cash_box(1, "4.00")])
        ])
      ]

      assert {:ok, scan} =
               Ledger.ingest_scan(scan_with(reads, %{collected_on: ~D[2026-11-01]}))

      page = hd(Scans.get_scan_with_pages!(scan.id).pages)

      assert {:ok, _excluded} = Ledger.exclude_page(scan, page, :blank_page)
      assert {:ok, posted} = Ledger.post_scan(scan)
      assert Repo.aggregate(Payment, :count) == 0

      assert {:ok, included} =
               Ledger.include_page(posted, Repo.get!(Chathams.Scans.Page, page.id))

      assert included.excluded_at == nil
      assert [payment] = Ledger.payments_for_scan(posted)
      assert Decimal.equal?(payment.amount, Decimal.new("4.00"))
      assert payment.row_id
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("6.00"))
    end

    test "keeps a legacy cash payment with no box link when the page is included again" do
      staff = staff_fixture()

      reads = [
        page(1, [
          printed_row(1, staff.sid, boxes: [price_box(1, "10.00"), cash_box(1, "4.00")])
        ])
      ]

      {:ok, scan} = scan_with(reads, %{collected_on: ~D[2026-11-01]}) |> Ledger.ingest_scan()
      page = hd(Scans.get_scan_with_pages!(scan.id).pages)
      {:ok, posted} = Ledger.post_scan(scan)

      payment_ids = Enum.map(Ledger.payments_for_scan(posted), & &1.id)

      Repo.update_all(
        from(p in Payment, where: p.id in ^payment_ids),
        set: [cash_paid_box_read_id: nil]
      )

      assert {:ok, _excluded} = Ledger.exclude_page(posted, page, :blank_page)
      assert {:ok, _included} = Ledger.include_page(posted, Repo.get!(Page, page.id))

      assert [payment] = Ledger.payments_for_scan(posted)
      assert payment.cash_paid_box_read_id == nil
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("6.00"))
    end

    test "refuses a page with a row that has no staff member" do
      reads = [page(1, [printed_row(1, "???????", boxes: [price_box(1, "2.00")])])]
      assert {:ok, scan} = Ledger.ingest_scan(scan_with(reads))
      page = hd(Scans.get_scan_with_pages!(scan.id).pages)

      assert {:ok, _excluded} = Ledger.exclude_page(scan, page, :blank_page)
      assert {:ok, posted} = Ledger.post_scan(scan)

      assert {:error, {:blocked, blockers}} =
               Ledger.include_page(posted, Repo.get!(Chathams.Scans.Page, page.id))

      assert Enum.any?(blockers, &match?({:row_without_staff, _row}, &1))
      assert Repo.get!(Chathams.Scans.Page, page.id).excluded_at
      assert Repo.aggregate(Payment, :count) == 0
    end

    test "refuses a page with a box that was never reviewed" do
      staff = staff_fixture()

      reads = [
        page(1, [
          printed_row(1, staff.sid, boxes: [price_box(1, "2.00", score: 0.4)])
        ])
      ]

      assert {:ok, scan} = Ledger.ingest_scan(scan_with(reads))
      page = hd(Scans.get_scan_with_pages!(scan.id).pages)

      assert {:ok, _excluded} = Ledger.exclude_page(scan, page, :blank_page)
      assert {:ok, posted} = Ledger.post_scan(scan)

      assert {:error, {:blocked, blockers}} =
               Ledger.include_page(posted, Repo.get!(Chathams.Scans.Page, page.id))

      assert Enum.any?(
               blockers,
               &match?({:open_flag, %Flag{kind: :low_score_amount}}, &1)
             )

      assert Repo.get!(Chathams.Scans.Page, page.id).excluded_at
    end
  end

  describe "post_scan/2" do
    test "refuses while a flag is open and writes nothing" do
      staff = staff_fixture()

      reads = [
        page(1, [
          printed_row(1, staff.sid, boxes: [price_box(1, "2.50", score: 0.4)])
        ])
      ]

      assert {:ok, scan} = Ledger.ingest_scan(scan_with(reads))

      assert {:error, {:blocked, blockers}} = Ledger.post_scan(scan)
      assert Enum.any?(blockers, &match?({:open_flag, %Flag{kind: :low_score_amount}}, &1))

      assert Repo.get!(Chathams.Scans.Scan, scan.id).status == "in_review"
      assert Repo.aggregate(Payment, :count) == 0
    end

    test "refuses a row with filled boxes and no staff member" do
      reads = [page(1, [printed_row(1, "ZZZ9999", boxes: [price_box(1, "2.00")])])]
      assert {:ok, scan} = Ledger.ingest_scan(scan_with(reads))

      assert {:error, {:blocked, blockers}} = Ledger.post_scan(scan)
      assert Enum.any?(blockers, &match?({:open_flag, %Flag{kind: :handwritten_sid}}, &1))
      assert Enum.any?(blockers, &match?({:row_without_staff, _row}, &1))
    end

    test "posts in one transaction with cash payments and read-only amounts" do
      staff = staff_fixture()

      reads = [
        page(1, [
          printed_row(1, staff.sid, boxes: [price_box(1, "10.00"), cash_box(1, "4.00")])
        ])
      ]

      assert {:ok, scan} = Ledger.ingest_scan(scan_with(reads, %{collected_on: ~D[2026-11-01]}))
      assert Ledger.list_flags(scan) == []

      assert {:ok, posted} = Ledger.post_scan(scan)
      assert posted.status == "posted"
      assert posted.posted_at

      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("6.00"))

      purchase =
        Repo.one(
          from p in Purchase,
            join: r in Chathams.Ledger.Row,
            on: r.id == p.row_id,
            join: pg in Page,
            on: pg.id == r.page_id,
            where: pg.scan_id == ^posted.id
        )

      assert {:error, :posted} = Ledger.confirm_box(posted, purchase)

      assert {:error, {:not_in_review, _scan}} = Ledger.post_scan(posted)
    end

    test "runs the duplicate check again at Post against scans posted since upload" do
      staff = staff_fixture()

      reads = [
        page(1, [
          printed_row(1, staff.sid,
            boxes: [
              price_box(1, "1.00"),
              price_box(2, "2.00"),
              price_box(3, "3.00")
            ]
          )
        ])
      ]

      earlier = scan_with(reads, %{original_file_name: "earlier.pdf"})
      assert {:ok, earlier} = Ledger.ingest_scan(earlier)

      later = scan_with(reads, %{original_file_name: "later.pdf"})
      assert {:ok, later} = Ledger.ingest_scan(later)

      assert [%Flag{duplicate: duplicate}] = Ledger.list_flags(later)
      assert {:ok, _} = Ledger.decide_duplicate(later, duplicate, :keep)
      assert {:ok, _posted} = Ledger.post_scan(later)

      assert {:error, {:blocked, blockers}} = Ledger.post_scan(earlier)
      assert Enum.any?(blockers, &match?({:undecided_duplicate, _flag}, &1))
    end
  end

  describe "balances/1 and balance/2" do
    test "adds purchases and adjustments and subtracts payments, as of a date" do
      staff = staff_fixture()
      other = staff_fixture()
      zero = staff_fixture()

      reads = [
        page(1, [
          printed_row(1, staff.sid, boxes: [price_box(1, "10.00"), cash_box(1, "4.00")])
        ])
      ]

      assert {:ok, scan} =
               Ledger.ingest_scan(scan_with(reads, %{collected_on: ~D[2026-11-01]}))

      assert {:ok, _posted} = Ledger.post_scan(scan)

      {:ok, _adjustment} =
        Ledger.record_adjustment(%{
          staff_sid: other.sid,
          amount: "2.00",
          reason: "test",
          entry_date: ~D[2026-11-03]
        })

      {:ok, _payment} =
        Ledger.record_payment(%{
          staff_sid: other.sid,
          amount: "3.00",
          method: "bank_transfer",
          received_on: ~D[2026-11-02]
        })

      balances = Ledger.balances()
      assert Decimal.equal?(balances[staff.sid], Decimal.new("6.00"))
      assert Decimal.equal?(balances[other.sid], Decimal.new("-1.00"))
      refute Map.has_key?(balances, zero.sid)

      assert Decimal.equal?(Ledger.balance(zero), Decimal.new("0.00"))
      assert Decimal.equal?(Ledger.balance(staff.sid), balances[staff.sid])

      assert Ledger.balances(~D[2026-10-31]) == %{}

      as_of_two = Ledger.balances(~D[2026-11-02])
      assert Decimal.equal?(as_of_two[staff.sid], Decimal.new("6.00"))
      assert Decimal.equal?(as_of_two[other.sid], Decimal.new("-3.00"))
    end

    test "an excluded page drops out of the balance, before or after Post" do
      staff = staff_fixture()

      reads = [
        page(1, [
          printed_row(1, staff.sid, boxes: [price_box(1, "10.00"), cash_box(1, "4.00")])
        ])
      ]

      assert {:ok, scan} = Ledger.ingest_scan(scan_with(reads))
      assert {:ok, posted} = Ledger.post_scan(scan)
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("6.00"))

      page = hd(Scans.get_scan_with_pages!(posted.id).pages)
      assert {:ok, _excluded} = Ledger.exclude_page(posted, page, :blank_page)
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("0.00"))

      assert {:ok, _included} =
               Ledger.include_page(posted, Repo.get!(Chathams.Scans.Page, page.id))

      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("6.00"))
    end
  end

  describe "collections and periods" do
    test "are derived from collection dates, newest first, with the first period open" do
      scan_fixture(%{collected_on: ~D[2026-10-15], original_file_name: "a.pdf"})
      scan_fixture(%{collected_on: ~D[2026-10-15], original_file_name: "b.pdf"})
      scan_fixture(%{collected_on: ~D[2026-10-01], original_file_name: "c.pdf"})
      scan_fixture(%{collected_on: ~D[2026-09-01], original_file_name: "d.pdf", status: "failed"})

      assert [newest, oldest] = Ledger.list_collections()

      assert newest.collected_on == ~D[2026-10-15]
      assert length(newest.scans) == 2

      assert oldest.collected_on == ~D[2026-10-01]
      assert length(oldest.scans) == 1

      assert Ledger.period_for(~D[2026-10-15]) ==
               %Chathams.Ledger.Period{from: ~D[2026-10-01], through: ~D[2026-10-15]}

      assert Ledger.period_for(~D[2026-10-01]) ==
               %Chathams.Ledger.Period{from: nil, through: ~D[2026-10-01]}
    end
  end

  describe "staff_history/1" do
    test "groups one staff member's posted records by collection, newest first, with closing balances" do
      staff = staff_fixture()
      other = staff_fixture()

      first =
        [
          page(1, [
            printed_row(1, staff.sid,
              boxes: [price_box(1, "2.50"), price_box(2, "1.20"), cash_box(1, "1.00")]
            ),
            printed_row(2, other.sid, boxes: [price_box(1, "9.99")])
          ])
        ]
        |> scan_with(%{collected_on: ~D[2026-10-01]})

      assert {:ok, first} = Ledger.ingest_scan(first)
      assert {:ok, _posted} = Ledger.post_scan(first)

      {:ok, transfer} =
        Ledger.record_payment(%{
          staff_sid: staff.sid,
          amount: "2.00",
          method: "bank_transfer",
          received_on: ~D[2026-10-10]
        })

      second =
        [page(1, [printed_row(1, staff.sid, boxes: [price_box(1, "3.00")])])]
        |> scan_with(%{collected_on: ~D[2026-10-15], original_file_name: "second.pdf"})

      assert {:ok, second} = Ledger.ingest_scan(second)
      assert {:ok, _posted} = Ledger.post_scan(second)

      {:ok, adjustment} =
        Ledger.record_adjustment(%{
          staff_sid: staff.sid,
          amount: "0.50",
          reason: "Missed a coffee",
          entry_date: ~D[2026-10-20]
        })

      {:ok, late} =
        Ledger.record_payment(%{
          staff_sid: staff.sid,
          amount: "5.00",
          method: "bank_transfer",
          received_on: ~D[2026-10-25]
        })

      assert [open, newest, oldest] = Ledger.staff_history(staff)

      assert open.collected_on == nil
      assert open.purchases == []
      assert Enum.map(open.payments, & &1.id) == [late.id]
      assert Enum.map(open.adjustments, & &1.id) == [adjustment.id]
      assert Decimal.equal?(open.closing_balance, Decimal.new("-0.80"))

      assert newest.collected_on == ~D[2026-10-15]
      assert amounts(newest.purchases) == ["3.00"]
      assert Enum.map(newest.payments, & &1.id) == [transfer.id]
      assert newest.adjustments == []
      assert Decimal.equal?(newest.closing_balance, Decimal.new("3.70"))

      assert oldest.collected_on == ~D[2026-10-01]
      assert amounts(oldest.purchases) == ["2.50", "1.20"]
      assert amounts(oldest.payments) == ["1.00"]
      assert Decimal.equal?(oldest.closing_balance, Decimal.new("2.70"))

      assert Decimal.equal?(open.closing_balance, Ledger.balance(staff))
      assert [only] = Ledger.staff_history(other.sid)
      assert amounts(only.purchases) == ["9.99"]
    end

    test "leaves out scans not yet posted and a staff member with no records has no history" do
      staff = staff_fixture()

      [page(1, [printed_row(1, staff.sid, boxes: [price_box(1, "2.50")])])]
      |> scan_with()
      |> Ledger.ingest_scan()

      assert Ledger.staff_history(staff) == []
    end
  end

  describe "record_payment/2" do
    test "records a cash payment once and moves the balance" do
      staff = staff_fixture()
      actor = admin_context()

      assert {:ok, payment} =
               Ledger.record_payment(
                 %{
                   staff_sid: String.downcase(staff.sid),
                   amount: "12.50",
                   method: :cash,
                   received_on: ~D[2026-11-02]
                 },
                 audit_context: actor
               )

      assert payment.staff_sid == staff.sid
      assert payment.recorded_by_id == actor.user_id
      assert payment.method == "cash"
      assert payment.received_on == ~D[2026-11-02]
      assert Decimal.equal?(payment.amount, Decimal.new("12.50"))

      assert Enum.any?(Ledger.list_payments(), &(&1.id == payment.id))
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("-12.50"))

      assert [log] = Audit.list_all(where: [action: "app.payment_recorded"])
      assert log.user_id == actor.user_id
      assert log.params["payment_id"] == payment.id
      assert log.params["staff_sid"] == staff.sid
      assert log.params["amount"] == "12.50"
      assert log.params["method"] == "cash"
    end

    test "records a bank transfer and defaults the date to today" do
      staff = staff_fixture()

      assert {:ok, payment} =
               Ledger.record_payment(%{
                 staff_sid: staff.sid,
                 amount: Decimal.new("5.00"),
                 method: "bank_transfer"
               })

      assert payment.method == "bank_transfer"
      assert payment.received_on == Chathams.Clock.today()
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("-5.00"))
    end

    test "refuses an unknown staff member, a bad method, or an empty amount" do
      staff = staff_fixture()

      assert {:error, %Ecto.Changeset{} = changeset} =
               Ledger.record_payment(%{
                 staff_sid: "NOPE999",
                 amount: "5.00",
                 method: "cash"
               })

      assert errors_on(changeset).staff_sid

      assert {:error, %Ecto.Changeset{} = changeset} =
               Ledger.record_payment(%{
                 staff_sid: staff.sid,
                 amount: "5.00",
                 method: "cheque"
               })

      assert errors_on(changeset).method

      assert {:error, %Ecto.Changeset{} = changeset} =
               Ledger.record_payment(%{staff_sid: staff.sid, amount: "0.00", method: "cash"})

      assert errors_on(changeset).amount
      assert Ledger.list_payments() == []
      assert Ledger.balances() == %{}
    end

    test "refuses an amount out of range, too precise or not a number" do
      staff = staff_fixture()

      for amount <- ["100000000", "1e9", "1.234", "0.004", "NaN", "Infinity"] do
        assert {:error, %Ecto.Changeset{errors: errors}} =
                 Ledger.record_payment(%{staff_sid: staff.sid, amount: amount, method: "cash"})

        assert Keyword.has_key?(errors, :amount)
      end

      assert Ledger.list_payments() == []
      assert Ledger.balances() == %{}
    end
  end

  describe "record_adjustment/2" do
    test "records a signed amount with a reason and moves the balance" do
      staff = staff_fixture()
      actor = admin_context()

      assert {:ok, write_off} =
               Ledger.record_adjustment(
                 %{staff_sid: staff.sid, amount: "-8.00", reason: "Write off"},
                 audit_context: actor
               )

      assert write_off.entry_date == Chathams.Clock.today()
      assert write_off.entered_by_id == actor.user_id
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("-8.00"))

      assert {:ok, _charge} =
               Ledger.record_adjustment(%{
                 staff_sid: staff.sid,
                 amount: "3.00",
                 reason: "Bought off sheet",
                 entry_date: ~D[2026-11-01]
               })

      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("-5.00"))

      assert log =
               Audit.list_all(where: [action: "app.adjustment_recorded"])
               |> Enum.find(&(&1.params["amount"] == "3.00"))

      assert log.params["staff_sid"] == staff.sid
      assert log.params["reason"] == "Bought off sheet"
    end

    test "requires a reason and a non-zero amount" do
      staff = staff_fixture()

      assert {:error, %Ecto.Changeset{} = changeset} =
               Ledger.record_adjustment(%{staff_sid: staff.sid, amount: "1.00", reason: "  "})

      assert errors_on(changeset).reason

      assert {:error, %Ecto.Changeset{} = changeset} =
               Ledger.record_adjustment(%{staff_sid: staff.sid, amount: "0.00", reason: "typo"})

      assert errors_on(changeset).amount
      assert Ledger.balances() == %{}
    end

    test "refuses an amount out of range, too precise or not a number" do
      staff = staff_fixture()

      for amount <- ["100000000", "1.234", "NaN", "Infinity", "-Infinity"] do
        assert {:error, %Ecto.Changeset{errors: errors}} =
                 Ledger.record_adjustment(%{
                   staff_sid: staff.sid,
                   amount: amount,
                   reason: "Typo"
                 })

        assert Keyword.has_key?(errors, :amount)
      end

      assert Ledger.balances() == %{}
    end
  end

  describe "record_cash_count/2" do
    test "records a count without changing a balance" do
      staff = staff_fixture()
      actor = admin_context()

      assert {:ok, cash_count} =
               Ledger.record_cash_count(%{amount: "120.00"}, audit_context: actor)

      assert cash_count.counted_on == Chathams.Clock.today()
      assert cash_count.counted_by_id == actor.user_id
      assert Decimal.equal?(cash_count.amount, Decimal.new("120.00"))

      assert Ledger.balances() == %{}
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("0.00"))

      assert [log] = Audit.list_all(where: [action: "app.cash_count_recorded"])
      assert log.params["cash_count_id"] == cash_count.id
      assert log.params["amount"] == "120.00"
    end

    test "refuses a negative amount" do
      assert {:error, %Ecto.Changeset{} = changeset} =
               Ledger.record_cash_count(%{amount: "-1.00"})

      assert errors_on(changeset).amount
      assert Ledger.list_cash_counts() == []
    end

    test "refuses an amount out of range, too precise or not a number" do
      for amount <- ["100000000", "1.234", "NaN", "Infinity"] do
        assert {:error, %Ecto.Changeset{errors: errors}} =
                 Ledger.record_cash_count(%{amount: amount})

        assert Keyword.has_key?(errors, :amount)
      end

      assert Ledger.list_cash_counts() == []
    end
  end

  describe "correct_purchase/5" do
    test "edits a posted amount in place and records who, why, old and new" do
      staff = staff_fixture()
      actor = admin_context()
      {posted, purchase} = posted_scan(staff, "10.00")

      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("10.00"))

      assert {:ok, corrected} =
               Ledger.correct_purchase(posted, purchase, "7.50", "Late-found error",
                 audit_context: actor
               )

      assert corrected.id == purchase.id
      assert Decimal.equal?(corrected.amount, Decimal.new("7.50"))
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("7.50"))

      assert {:ok, _corrected_again} =
               Ledger.correct_purchase(posted, corrected, "8.00", "Second look",
                 audit_context: actor
               )

      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("8.00"))

      # Both entries can share a timestamp, so order by id, the insert order.
      assert [first, log] =
               [where: [action: "app.purchase_corrected"]]
               |> Audit.list_all()
               |> Enum.sort_by(& &1.id)

      assert first.params["purchase_id"] == purchase.id
      assert first.params["old_amount"] == "10.00"
      assert first.params["new_amount"] == "7.50"
      assert first.params["reason"] == "Late-found error"
      assert first.user_id == actor.user_id

      assert log.params["old_amount"] == "7.50"
      assert log.params["new_amount"] == "8.00"
    end

    test "requires a reason and refuses a scan that is not posted" do
      staff = staff_fixture()

      reads = [
        page(1, [printed_row(1, staff.sid, boxes: [price_box(1, "10.00")])])
      ]

      assert {:ok, in_review} = Ledger.ingest_scan(scan_with(reads))
      purchase = Repo.one(Purchase)

      assert {:error, :not_posted} =
               Ledger.correct_purchase(in_review, purchase, "7.50", "Late-found error")

      assert {:ok, posted} = Ledger.post_scan(in_review)

      assert {:error, %Ecto.Changeset{} = changeset} =
               Ledger.correct_purchase(posted, purchase, "7.50", "  ")

      assert errors_on(changeset).reason

      assert {:error, %Ecto.Changeset{} = changeset} =
               Ledger.correct_purchase(posted, purchase, "-1.00", "Typo")

      assert errors_on(changeset).amount
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("10.00"))
    end

    test "refuses an amount out of range, too precise or not a number" do
      staff = staff_fixture()
      {posted, purchase} = posted_scan(staff, "10.00")

      for amount <- ["100000000", "1.234", "NaN", "Infinity"] do
        assert {:error, %Ecto.Changeset{errors: errors}} =
                 Ledger.correct_purchase(posted, purchase, amount, "Typo")

        assert Keyword.has_key?(errors, :amount)
      end

      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("10.00"))
    end
  end

  describe "correct_payment/5" do
    test "edits a posted cash payment in place and records who, why, old and new" do
      staff = staff_fixture()
      actor = admin_context()

      reads = [
        page(1, [
          printed_row(1, staff.sid, boxes: [price_box(1, "10.00"), cash_box(1, "4.00")])
        ])
      ]

      scan = scan_with(reads)
      {:ok, scan} = Ledger.ingest_scan(scan)
      {:ok, posted} = Ledger.post_scan(scan)
      payment = Repo.one(from p in Payment, where: p.staff_sid == ^staff.sid)

      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("6.00"))
      received_on = payment.received_on
      row_id = payment.row_id

      assert {:ok, corrected} =
               Ledger.correct_payment(posted, payment, "6.00", "Misread cash box",
                 audit_context: actor
               )

      assert corrected.id == payment.id
      assert Decimal.equal?(corrected.amount, Decimal.new("6.00"))
      assert corrected.received_on == received_on
      assert corrected.row_id == row_id
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("4.00"))

      assert [log] = Audit.list_all(where: [action: "app.payment_corrected"])
      assert log.params["payment_id"] == payment.id
      assert log.params["old_amount"] == "4.00"
      assert log.params["new_amount"] == "6.00"
      assert log.params["reason"] == "Misread cash box"
      assert log.user_id == actor.user_id
    end

    test "requires a reason and rejects an unposted scan" do
      staff = staff_fixture()
      actor = admin_context()

      reads = [
        page(1, [
          printed_row(1, staff.sid, boxes: [price_box(1, "10.00"), cash_box(1, "4.00")])
        ])
      ]

      scan = scan_with(reads)
      {:ok, scan} = Ledger.ingest_scan(scan)
      {:ok, posted} = Ledger.post_scan(scan)
      payment = Repo.one(from p in Payment, where: p.staff_sid == ^staff.sid)

      assert {:error, %Ecto.Changeset{} = changeset} =
               Ledger.correct_payment(posted, payment, "6.00", "  ", audit_context: actor)

      assert errors_on(changeset).reason
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("6.00"))

      other = scan_with(reads)
      {:ok, other} = Ledger.ingest_scan(other)

      assert {:error, :not_posted} =
               Ledger.correct_payment(other, payment, "6.00", "Misread cash box",
                 audit_context: actor
               )
    end

    test "updates the cash paid box read linked to the corrected payment" do
      staff = staff_fixture()
      actor = admin_context()

      reads = [
        page(1, [
          printed_row(1, staff.sid, boxes: [price_box(1, "10.00"), cash_box(1, "4.00")])
        ])
      ]

      scan = scan_with(reads)
      {:ok, scan} = Ledger.ingest_scan(scan)
      {:ok, posted} = Ledger.post_scan(scan)
      payment = Repo.one(from p in Payment, where: p.staff_sid == ^staff.sid)
      [%{rows: [%{boxes: boxes}]}] = Ledger.list_review_pages(posted)
      cash_box = Enum.find(boxes, &match?(%CashPaidBoxRead{}, &1))
      assert payment.cash_paid_box_read_id == cash_box.id

      assert {:ok, _corrected} =
               Ledger.correct_payment(posted, payment, "6.00", "Misread cash box",
                 audit_context: actor
               )

      assert Decimal.equal?(
               Repo.get!(CashPaidBoxRead, cash_box.id).amount,
               Decimal.new("6.00")
             )
    end

    test "refuses an amount out of range, too precise or not a number" do
      staff = staff_fixture()

      reads = [
        page(1, [
          printed_row(1, staff.sid, boxes: [price_box(1, "10.00"), cash_box(1, "4.00")])
        ])
      ]

      {:ok, posted} = scan_with(reads) |> Ledger.ingest_scan() |> elem(1) |> Ledger.post_scan()
      payment = Repo.one(from p in Payment, where: p.staff_sid == ^staff.sid)

      for amount <- ["100000000", "1.234", "NaN", "Infinity"] do
        assert {:error, %Ecto.Changeset{errors: errors}} =
                 Ledger.correct_payment(posted, payment, amount, "Typo")

        assert Keyword.has_key?(errors, :amount)
      end

      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("6.00"))
    end
  end

  describe "concurrent Post" do
    test "records one cash payment when two admins post the same scan at once" do
      {scan_id, staff_sid} =
        unboxed_run(fn ->
          staff = staff_fixture()

          reads = [
            page(1, [
              printed_row(1, staff.sid, boxes: [price_box(1, "10.00"), cash_box(1, "4.00")])
            ])
          ]

          {:ok, scan} = scan_with(reads) |> Ledger.ingest_scan()
          {scan.id, staff.sid}
        end)

      on_exit(fn -> cleanup_scans_and_staff([scan_id], [staff_sid]) end)

      results =
        concurrently([
          fn -> Ledger.post_scan(Repo.get!(Scan, scan_id)) end,
          fn -> Ledger.post_scan(Repo.get!(Scan, scan_id)) end
        ])

      assert Enum.count(results, &match?({:ok, _}, &1)) == 1
      assert Enum.count(results, &match?({:error, {:not_in_review, _}}, &1)) == 1
      assert payment_count([scan_id]) == 1
      assert Decimal.equal?(balance_for(staff_sid), Decimal.new("6.00"))
    end

    test "posts only one of two scans holding the same sheet" do
      {scan_ids, staff_sid} =
        unboxed_run(fn ->
          staff = staff_fixture()

          sheet = fn third ->
            [price_box(1, "1.00"), price_box(2, "2.00"), price_box(3, third)]
          end

          first =
            scan_with([
              page(1, [printed_row(1, staff.sid, boxes: sheet.("9.00"))])
            ])

          {:ok, first} = Ledger.ingest_scan(first)

          second =
            scan_with([
              page(1, [printed_row(1, staff.sid, boxes: sheet.("3.00"))])
            ])

          {:ok, second} = Ledger.ingest_scan(second)
          assert Ledger.list_flags(second) == []

          [%{rows: [%{boxes: [_, _, first_third]}]}] = Ledger.list_review_pages(first)
          {:ok, _saved} = Ledger.save_box_amount(first, first_third, "3.00")
          [%{rows: [%{boxes: [_, _, second_third]}]}] = Ledger.list_review_pages(second)
          {:ok, _saved} = Ledger.save_box_amount(second, second_third, "9.00")
          {[first.id, second.id], staff.sid}
        end)

      on_exit(fn -> cleanup_scans_and_staff(scan_ids, [staff_sid]) end)

      results =
        concurrently([
          fn -> Ledger.post_scan(Repo.get!(Scan, Enum.at(scan_ids, 0))) end,
          fn -> Ledger.post_scan(Repo.get!(Scan, Enum.at(scan_ids, 1))) end
        ])

      assert Enum.count(results, &match?({:ok, _}, &1)) == 1

      blocked =
        Enum.find_value(results, fn
          {:error, {:blocked, blockers}} -> blockers
          _ -> nil
        end)

      assert Enum.any?(blocked, &match?({:undecided_duplicate, _flag}, &1))

      statuses =
        unboxed_run(fn ->
          Repo.all(from s in Scan, where: s.id in ^scan_ids, select: s.status)
        end)

      assert Enum.sort(statuses) == ["in_review", "posted"]
    end
  end

  describe "concurrent page inclusion" do
    test "records one cash payment when two admins include the same posted page at once" do
      {scan_id, page_id, staff_sid} =
        unboxed_run(fn ->
          staff = staff_fixture()

          reads = [
            page(1, [
              printed_row(1, staff.sid, boxes: [price_box(1, "10.00"), cash_box(1, "4.00")])
            ])
          ]

          {:ok, scan} = scan_with(reads) |> Ledger.ingest_scan()
          [%{page: page}] = Ledger.list_review_pages(scan)
          {:ok, page} = Ledger.exclude_page(scan, page, :blank_page)
          {:ok, _posted} = Ledger.post_scan(scan)
          {scan.id, page.id, staff.sid}
        end)

      on_exit(fn -> cleanup_scans_and_staff([scan_id], [staff_sid]) end)

      results =
        concurrently([
          fn -> Ledger.include_page(Repo.get!(Scan, scan_id), Repo.get!(Page, page_id)) end,
          fn -> Ledger.include_page(Repo.get!(Scan, scan_id), Repo.get!(Page, page_id)) end
        ])

      assert Enum.all?(results, &match?({:ok, %Page{excluded_at: nil}}, &1))
      assert payment_count([scan_id]) == 1
      assert Decimal.equal?(balance_for(staff_sid), Decimal.new("6.00"))
    end

    test "blocks inclusion while another scan of the same sheet commits its Post" do
      {scan_a_id, scan_b_id, page_a_id, staff_sid} =
        unboxed_run(fn ->
          staff = staff_fixture()

          sheet_a = [
            page(1, [
              printed_row(1, staff.sid,
                boxes: [price_box(1, "1.00"), price_box(2, "2.00"), price_box(3, "3.00")]
              )
            ])
          ]

          {:ok, scan_a} =
            scan_with(sheet_a, %{original_file_name: "a.pdf"}) |> Ledger.ingest_scan()

          [%{page: page_a}] = Ledger.list_review_pages(scan_a)
          {:ok, page_a} = Ledger.exclude_page(scan_a, page_a, :blank_page)
          {:ok, _posted_a} = Ledger.post_scan(scan_a)

          sheet_b = [
            page(1, [
              printed_row(1, staff.sid,
                boxes: [price_box(1, "1.00"), price_box(2, "2.00"), price_box(3, "1.00")]
              )
            ])
          ]

          {:ok, scan_b} =
            scan_with(sheet_b, %{original_file_name: "b.pdf"}) |> Ledger.ingest_scan()

          [%{rows: [%{boxes: [first, second, third]}]}] = Ledger.list_review_pages(scan_b)
          {:ok, _} = Ledger.confirm_box(scan_b, first)
          {:ok, _} = Ledger.confirm_box(scan_b, second)
          {:ok, _} = Ledger.save_box_amount(scan_b, third, "3.00")

          {scan_a.id, scan_b.id, page_a.id, staff.sid}
        end)

      on_exit(fn -> cleanup_scans_and_staff([scan_a_id, scan_b_id], [staff_sid]) end)

      parent = self()

      holder =
        Task.async(fn ->
          unboxed_run(fn ->
            Repo.transaction(fn ->
              Repo.query!("SELECT id FROM scans WHERE id = $1 FOR UPDATE", [scan_b_id])
              send(parent, {:row_locked, self()})

              receive do
                :release -> :ok
              end
            end)
          end)
        end)

      assert_receive {:row_locked, _pid}, 10_000

      poster =
        Task.async(fn ->
          unboxed_run(fn -> Ledger.post_scan(Repo.get!(Scan, scan_b_id)) end)
        end)

      assert :ok = wait_for_post_lock(true)

      include_task =
        Task.async(fn ->
          unboxed_run(fn ->
            Ledger.include_page(Repo.get!(Scan, scan_a_id), Repo.get!(Page, page_a_id))
          end)
        end)

      settled = await_inclusion_settled(include_task)

      send(holder.pid, :release)
      assert {:ok, _} = Task.await(holder, 10_000)
      assert {:ok, %Scan{status: "posted"}} = Task.await(poster, 15_000)

      include_result =
        case settled do
          {:done, result} -> result
          :waiting -> Task.await(include_task, 15_000)
          :timeout -> flunk("inclusion neither finished nor waited for the Post lock")
        end

      assert {:error, {:blocked, blockers}} = include_result
      assert Enum.any?(blockers, &match?({:undecided_duplicate, _flag}, &1))
      assert unboxed_run(fn -> Repo.get!(Page, page_a_id).excluded_at end)
      assert Decimal.equal?(balance_for(staff_sid), Decimal.new("6.00"))
    end
  end

  describe "included pages" do
    test "settles boxes and rows on an excluded page of a posted scan while included pages stay read-only" do
      staff = staff_fixture()
      newcomer = staff_fixture()

      reads = [
        page(1, [
          printed_row(1, staff.sid, boxes: [price_box(1, "2.00", score: 0.4)]),
          printed_row(2, "NEW0001", boxes: [price_box(1, "1.00", score: 0.4)])
        ]),
        page(2, [printed_row(1, staff.sid, boxes: [price_box(1, "5.00")])])
      ]

      {:ok, scan} = scan_with(reads) |> Ledger.ingest_scan()
      [review_one, _review_two] = Ledger.list_review_pages(scan)
      {:ok, _excluded} = Ledger.exclude_page(scan, review_one.page, :blank_page)
      {:ok, posted} = Ledger.post_scan(scan)
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("5.00"))

      [review_one, review_two] = Ledger.list_review_pages(posted)
      box_two = hd(hd(review_two.rows).boxes)
      assert {:error, :posted} = Ledger.confirm_box(posted, box_two)
      assert {:error, :posted} = Ledger.save_box_amount(posted, box_two, "7.00")

      [%{row: _printed, boxes: [printed_box]}, %{row: blank, boxes: [blank_box]}] =
        review_one.rows

      assert {:ok, %Purchase{}} = Ledger.confirm_box(posted, printed_box)

      assert {:ok, %Chathams.Ledger.Row{staff_sid: sid}} =
               Ledger.match_row(posted, blank, newcomer.sid)

      assert sid == newcomer.sid

      assert {:error, {:blocked, blockers}} = Ledger.include_page(posted, review_one.page)

      assert Enum.any?(blockers, &match?({:open_flag, %Flag{kind: :low_score_amount}}, &1))

      assert {:ok, %Purchase{}} = Ledger.save_box_amount(posted, blank_box, "1.50")
      assert {:ok, %Page{excluded_at: nil}} = Ledger.include_page(posted, review_one.page)
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("7.00"))
      assert Decimal.equal?(Ledger.balance(newcomer), Decimal.new("1.50"))
    end

    test "flags an included page against a posted scan and keeps its duplicate decision" do
      staff = staff_fixture()

      first =
        scan_with([
          page(1, [printed_row(1, staff.sid, boxes: three_price_boxes())])
        ])

      {:ok, first} = Ledger.ingest_scan(first)
      [%{page: first_page}] = Ledger.list_review_pages(first)
      {:ok, _excluded} = Ledger.exclude_page(first, first_page, :blank_page)
      {:ok, first_posted} = Ledger.post_scan(first)

      second =
        scan_with([
          page(1, [printed_row(1, staff.sid, boxes: three_price_boxes())])
        ])

      {:ok, second} = Ledger.ingest_scan(second)
      assert Ledger.list_flags(second) == []
      {:ok, _second_posted} = Ledger.post_scan(second)
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("6.00"))

      [%{page: excluded_page}] = Ledger.list_review_pages(first_posted)
      assert {:error, {:blocked, blockers}} = Ledger.include_page(first_posted, excluded_page)

      assert Enum.any?(blockers, &match?({:undecided_duplicate, _flag}, &1))
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("6.00"))

      duplicate =
        Repo.one(
          from d in Chathams.Ledger.DuplicateFlag,
            where: d.page_id == ^excluded_page.id
        )

      assert duplicate.decision == nil
      assert duplicate.match_share == 100
      assert {:ok, _} = Ledger.decide_duplicate(first_posted, duplicate, :keep)
      assert {:ok, %Page{excluded_at: nil}} = Ledger.include_page(first_posted, excluded_page)
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("12.00"))

      [%{page: included_page}] = Ledger.list_review_pages(first_posted)
      {:ok, _} = Ledger.exclude_page(first_posted, included_page, :blank_page)
      assert {:ok, %Page{excluded_at: nil}} = Ledger.include_page(first_posted, included_page)
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("12.00"))
    end

    test "flags an included page against another scan still in review" do
      staff = staff_fixture()

      first =
        scan_with([
          page(1, [printed_row(1, staff.sid, boxes: three_price_boxes())])
        ])

      {:ok, first} = Ledger.ingest_scan(first)
      [%{page: first_page}] = Ledger.list_review_pages(first)
      {:ok, excluded} = Ledger.exclude_page(first, first_page, :blank_page)

      second =
        scan_with([
          page(1, [printed_row(1, staff.sid, boxes: three_price_boxes())])
        ])

      {:ok, second} = Ledger.ingest_scan(second)
      assert Ledger.list_flags(second) == []
      assert {:ok, %Page{excluded_at: nil}} = Ledger.include_page(first, excluded)
      assert [%Flag{kind: :duplicate_page, page: flagged_page}] = Ledger.list_flags(first)
      assert flagged_page.id == excluded.id
    end

    test "keeps each duplicate of an excluded page and includes it after the last one" do
      staff = staff_fixture()
      sheet = fn -> [page(1, [printed_row(1, staff.sid, boxes: three_price_boxes())])] end
      {posted, page} = posted_with_excluded_page(sheet.(), :duplicate)

      {:ok, second} = sheet.() |> scan_with() |> Ledger.ingest_scan()
      {:ok, _second} = Ledger.post_scan(second)

      assert {:error, {:blocked, [{:undecided_duplicate, first_duplicate}]}} =
               Ledger.include_page(posted, page)

      {:ok, third} = sheet.() |> scan_with() |> Ledger.ingest_scan()
      [%Flag{duplicate: third_duplicate}] = Ledger.list_flags(third)
      {:ok, _flag} = Ledger.decide_duplicate(third, third_duplicate, :keep)
      {:ok, _third} = Ledger.post_scan(third)
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("12.00"))

      assert {:ok, %{decision: "keep", page: %Page{excluded_at: %DateTime{}}}} =
               Ledger.decide_duplicate(posted, first_duplicate, :keep)

      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("12.00"))

      assert [%Flag{kind: :duplicate_page, duplicate: last_duplicate}] =
               Ledger.list_excluded_page_flags(posted, page)

      assert last_duplicate.id != first_duplicate.id

      assert {:ok, %{decision: "keep", page: %Page{excluded_at: nil}}} =
               Ledger.decide_duplicate(posted, last_duplicate, :keep)

      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("18.00"))
      assert {:ok, %Page{excluded_at: nil}} = Ledger.include_page(posted, page)
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("18.00"))
    end

    test "stores Keep while a box is open and includes the page once it is settled" do
      staff = staff_fixture()
      boxes = three_price_boxes() ++ [price_box(4, "4.00", score: 0.4)]

      {posted, page} =
        posted_with_excluded_page(
          [page(1, [printed_row(1, staff.sid, boxes: boxes)])],
          :duplicate
        )

      {:ok, other} =
        [page(1, [printed_row(1, staff.sid, boxes: three_price_boxes())])]
        |> scan_with()
        |> Ledger.ingest_scan()

      {:ok, _other} = Ledger.post_scan(other)

      assert {:error, {:blocked, _blockers}} = Ledger.include_page(posted, page)

      assert [%Flag{kind: :low_score_amount, box: box}, %Flag{duplicate: duplicate}] =
               Ledger.list_excluded_page_flags(posted, page)

      assert {:ok, %{decision: "keep", page: %Page{excluded_at: %DateTime{}}}} =
               Ledger.decide_duplicate(posted, duplicate, :keep)

      assert [%Flag{kind: :low_score_amount}] = Ledger.list_excluded_page_flags(posted, page)
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("6.00"))

      assert {:ok, %Purchase{}} = Ledger.confirm_box(posted, box)
      assert {:ok, %Page{excluded_at: nil}} = Ledger.include_page(posted, page)
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("16.00"))
    end

    test "including a posted page asks again when its duplicate was excluded" do
      staff = staff_fixture()
      reads = [page(1, [printed_row(1, staff.sid, boxes: three_price_boxes())])]

      assert {:ok, first} = Ledger.ingest_scan(scan_with(reads, %{original_file_name: "a.pdf"}))
      assert {:ok, _first} = Ledger.post_scan(first)
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("6.00"))

      assert {:ok, second} = Ledger.ingest_scan(scan_with(reads, %{original_file_name: "b.pdf"}))
      assert [%Flag{duplicate: duplicate, page: page}] = Ledger.list_flags(second)
      assert {:ok, _} = Ledger.decide_duplicate(second, duplicate, :exclude)
      assert {:ok, posted} = Ledger.post_scan(second)
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("6.00"))

      assert {:error, {:blocked, blockers}} =
               Ledger.include_page(posted, Repo.get!(Page, page.id))

      assert Enum.any?(blockers, &match?({:undecided_duplicate, _flag}, &1))
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("6.00"))

      duplicate = Repo.get!(Chathams.Ledger.DuplicateFlag, duplicate.id)
      assert duplicate.decision == nil
      assert {:ok, _flag} = Ledger.decide_duplicate(posted, duplicate, :keep)
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("12.00"))
    end

    test "including a page again keeps a duplicate Keep decision" do
      staff = staff_fixture()
      reads = [page(1, [printed_row(1, staff.sid, boxes: three_price_boxes())])]

      assert {:ok, _first} = Ledger.ingest_scan(scan_with(reads, %{original_file_name: "a.pdf"}))
      assert {:ok, second} = Ledger.ingest_scan(scan_with(reads, %{original_file_name: "b.pdf"}))
      assert [%Flag{duplicate: duplicate, page: page}] = Ledger.list_flags(second)
      assert {:ok, _} = Ledger.decide_duplicate(second, duplicate, :keep)
      assert {:ok, _excluded} = Ledger.exclude_page(second, page, :blank_page)

      assert {:ok, %Page{excluded_at: nil}} =
               Ledger.include_page(second, Repo.get!(Page, page.id))

      assert Ledger.list_flags(second) == []
      assert Repo.get!(Chathams.Ledger.DuplicateFlag, duplicate.id).decision == "keep"
    end

    test "asks on the included page when the pair's flag belongs to the other page" do
      staff = staff_fixture()
      reads = [page(1, [printed_row(1, staff.sid, boxes: three_price_boxes())])]

      assert {:ok, first} = Ledger.ingest_scan(scan_with(reads, %{original_file_name: "a.pdf"}))
      assert {:ok, second} = Ledger.ingest_scan(scan_with(reads, %{original_file_name: "b.pdf"}))
      [%{page: page_a}] = Ledger.list_review_pages(first)
      assert [%Flag{duplicate: duplicate, page: page_b}] = Ledger.list_flags(second)
      assert {:ok, _flag} = Ledger.decide_duplicate(second, duplicate, :exclude)
      assert {:ok, first_posted} = Ledger.post_scan(first)
      assert {:ok, second_posted} = Ledger.post_scan(second)
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("6.00"))

      assert {:ok, _excluded} = Ledger.exclude_page(first_posted, page_a, :blank_page)
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("0.00"))

      assert {:ok, %Page{excluded_at: nil}} =
               Ledger.include_page(second_posted, Repo.get!(Page, page_b.id))

      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("6.00"))

      assert {:error, {:blocked, [{:undecided_duplicate, flag}]}} =
               Ledger.include_page(first_posted, Repo.get!(Page, page_a.id))

      assert flag.page_id == page_a.id
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("6.00"))

      assert {:ok, _flag} = Ledger.decide_duplicate(first_posted, flag, :keep)
      assert Ledger.list_flags(second_posted) == []
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("6.00"))

      assert {:ok, %Page{excluded_at: nil}} =
               Ledger.include_page(first_posted, Repo.get!(Page, page_a.id))

      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("12.00"))
    end

    test "asks on the included page of a posted scan when the pair's flag is open on the other page" do
      staff = staff_fixture()
      row = printed_row(1, staff.sid, boxes: three_price_boxes())
      assert {:ok, scan} = Ledger.ingest_scan(scan_with([page(1, [row]), page(2, [row])]))
      assert [%Flag{page: page_two}] = Ledger.list_flags(scan)
      assert page_two.number == 2
      page_one = Enum.find(Scans.get_scan_with_pages!(scan.id).pages, &(&1.number == 1))
      assert {:ok, excluded} = Ledger.exclude_page(scan, page_one, :duplicate)
      assert {:ok, posted} = Ledger.post_scan(scan)
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("6.00"))

      assert {:error, {:blocked, [{:undecided_duplicate, flag}]}} =
               Ledger.include_page(posted, excluded)

      assert flag.page_id == page_one.id
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("6.00"))

      assert {:ok, %{page: %Page{excluded_at: nil}}} =
               Ledger.decide_duplicate(posted, flag, :keep)

      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("12.00"))
      assert Ledger.list_flags(posted) == []
    end

    test "moving the question to the included page records no Keep on the other page" do
      staff = staff_fixture()
      row = printed_row(1, staff.sid, boxes: three_price_boxes())
      assert {:ok, scan} = Ledger.ingest_scan(scan_with([page(1, [row]), page(2, [row])]))
      assert [%Flag{page: page_two}] = Ledger.list_flags(scan)
      page_one = Enum.find(Scans.get_scan_with_pages!(scan.id).pages, &(&1.number == 1))
      assert {:ok, page_one} = Ledger.exclude_page(scan, page_one, :duplicate)
      assert {:ok, posted} = Ledger.post_scan(scan)
      assert {:error, {:blocked, _blockers}} = Ledger.include_page(posted, page_one)

      assert {:ok, page_two} = Ledger.exclude_page(posted, page_two, :blank_page)
      assert {:ok, %Page{excluded_at: nil}} = Ledger.include_page(posted, page_one)
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("6.00"))

      assert {:error, {:blocked, [{:undecided_duplicate, flag}]}} =
               Ledger.include_page(posted, page_two)

      assert flag.page_id == page_two.id
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("6.00"))

      assert {:ok, _flag} = Ledger.decide_duplicate(posted, flag, :keep)
      assert {:ok, _page} = Ledger.include_page(posted, Repo.get!(Page, page_two.id))
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("12.00"))
    end

    test "reopens an Exclude on inclusion even when the match share has dropped" do
      staff = staff_fixture()
      reads = [page(1, [printed_row(1, staff.sid, boxes: three_price_boxes())])]

      assert {:ok, first} = Ledger.ingest_scan(scan_with(reads, %{original_file_name: "a.pdf"}))
      assert {:ok, second} = Ledger.ingest_scan(scan_with(reads, %{original_file_name: "b.pdf"}))
      assert [%Flag{duplicate: duplicate, page: page}] = Ledger.list_flags(second)
      assert {:ok, _} = Ledger.decide_duplicate(second, duplicate, :exclude)

      [%{rows: [%{boxes: boxes}]}] = Ledger.list_review_pages(first)
      third_box = Enum.find(boxes, &(&1.number == 3))
      assert {:ok, _box} = Ledger.save_box_amount(first, third_box, "4.00")
      assert {:ok, _first_posted} = Ledger.post_scan(first)
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("7.00"))

      assert {:ok, %Page{excluded_at: nil}} =
               Ledger.include_page(second, Repo.get!(Page, page.id))

      assert [%Flag{duplicate: reopened}] = Ledger.list_flags(second)
      assert reopened.id == duplicate.id
      assert reopened.decision == nil

      assert {:error, {:blocked, [{:undecided_duplicate, %{id: reopened_id}}]}} =
               Ledger.post_scan(second)

      assert reopened_id == duplicate.id
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("7.00"))

      assert {:ok, _flag} = Ledger.decide_duplicate(second, reopened, :keep)
      assert {:ok, _posted} = Ledger.post_scan(second)
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("13.00"))
    end

    test "reopens the included page's Exclude rather than the other page's Keep" do
      staff = staff_fixture()
      reads = [page(1, [printed_row(1, staff.sid, boxes: three_price_boxes())])]

      assert {:ok, first} = Ledger.ingest_scan(scan_with(reads, %{original_file_name: "a.pdf"}))
      assert {:ok, second} = Ledger.ingest_scan(scan_with(reads, %{original_file_name: "b.pdf"}))
      assert [%Flag{duplicate: other_flag}] = Ledger.list_flags(second)
      assert {:ok, _} = Ledger.decide_duplicate(second, other_flag, :keep)
      assert {:ok, second_posted} = Ledger.post_scan(second)
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("6.00"))

      [%{page: page_a}] = Ledger.list_review_pages(first)
      assert {:error, {:blocked, [{:undecided_duplicate, own_flag}]}} = Ledger.post_scan(first)
      assert own_flag.page_id == page_a.id
      assert {:ok, _} = Ledger.decide_duplicate(first, own_flag, :exclude)
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("6.00"))

      assert {:ok, %Page{excluded_at: nil}} =
               Ledger.include_page(first, Repo.get!(Page, page_a.id))

      assert [%Flag{duplicate: reopened}] = Ledger.list_flags(first)
      assert reopened.id == own_flag.id

      assert {:error, {:blocked, [{:undecided_duplicate, %{id: reopened_id}}]}} =
               Ledger.post_scan(first)

      assert reopened_id == own_flag.id
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("6.00"))
      assert Ledger.list_flags(second_posted) == []

      assert {:ok, _flag} = Ledger.decide_duplicate(first, reopened, :keep)
      assert {:ok, _posted} = Ledger.post_scan(first)
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("12.00"))
    end

    test "asks on inclusion when the included page's own boxes cover the other page" do
      staff = staff_fixture()

      short =
        page(1, [
          printed_row(1, staff.sid, boxes: three_price_boxes())
        ])

      long =
        page(1, [
          printed_row(1, staff.sid,
            boxes:
              three_price_boxes() ++
                [price_box(4, "4.00"), price_box(5, "5.00"), price_box(6, "6.00")]
          )
        ])

      assert {:ok, short_scan} =
               Ledger.ingest_scan(scan_with([short], %{original_file_name: "short.pdf"}))

      [%{page: short_page}] = Ledger.list_review_pages(short_scan)
      assert {:ok, _excluded} = Ledger.exclude_page(short_scan, short_page, :blank_page)
      assert {:ok, short_posted} = Ledger.post_scan(short_scan)
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("0.00"))

      assert {:ok, long_scan} =
               Ledger.ingest_scan(scan_with([long], %{original_file_name: "long.pdf"}))

      assert Ledger.list_flags(long_scan) == []
      assert {:ok, long_posted} = Ledger.post_scan(long_scan)
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("21.00"))

      assert {:error, {:blocked, [{:undecided_duplicate, flag}]}} =
               Ledger.include_page(short_posted, Repo.get!(Page, short_page.id))

      assert flag.page_id == short_page.id
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("21.00"))

      assert {:ok, _flag} = Ledger.decide_duplicate(short_posted, flag, :keep)
      assert Ledger.list_flags(long_posted) == []

      assert {:ok, %Page{excluded_at: nil}} =
               Ledger.include_page(short_posted, Repo.get!(Page, short_page.id))

      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("27.00"))
    end

    test "keeps boxes and rows read-only on a page excluded after Post" do
      staff = staff_fixture()
      other = staff_fixture()
      boxes = [price_box(1, "5.00"), cash_box(1, "2.00")]

      {:ok, scan} =
        [page(1, [printed_row(1, staff.sid, boxes: boxes)])]
        |> scan_with()
        |> Ledger.ingest_scan()

      {:ok, posted} = Ledger.post_scan(scan)

      [%{page: page, rows: [%{row: row, boxes: [price, cash]}]}] =
        Ledger.list_review_pages(posted)

      # Post and the exclusion fall in the same second here.
      {:ok, excluded} = Ledger.exclude_page(posted, page, :blank_page)
      refute Ledger.page_editable?(posted, excluded)

      for box <- [price, cash] do
        assert {:error, :posted} = Ledger.confirm_box(posted, box)
        assert {:error, :posted} = Ledger.save_box_amount(posted, box, "9.00")
        assert {:error, :posted} = Ledger.mark_box_empty(posted, box)
        assert {:error, :posted} = Ledger.mark_box_unreadable(posted, box)
      end

      assert {:error, :posted} = Ledger.add_box_amount(posted, row, :price_box, 2, "9.00")
      assert {:error, :posted} = Ledger.match_row(posted, row, other.sid)

      assert {:ok, %Page{excluded_at: nil}} = Ledger.include_page(posted, excluded)
      assert Decimal.equal?(Ledger.balance(staff), Decimal.new("3.00"))
      assert [_payment] = Ledger.payments_for_scan(posted)
    end

    test "keeps a page excluded before Post editable when it is excluded again" do
      staff = staff_fixture()

      {posted, page} =
        posted_with_excluded_page(
          [page(1, [printed_row(1, staff.sid, boxes: [price_box(1, "5.00")])])],
          :blank_page
        )

      assert {:ok, again} = Ledger.exclude_page(posted, page, :duplicate)
      assert again.exclusion_reason == "duplicate"
      assert Ledger.page_editable?(posted, again)

      [%{rows: [%{boxes: [box]}]}] = Ledger.list_review_pages(posted)
      assert {:ok, %Purchase{}} = Ledger.save_box_amount(posted, box, "4.00")
    end
  end

  defp posted_with_excluded_page(reads, reason) do
    {:ok, scan} = reads |> scan_with() |> Ledger.ingest_scan()
    [%{page: page}] = Ledger.list_review_pages(scan)
    {:ok, page} = Ledger.exclude_page(scan, page, reason)
    {:ok, posted} = Ledger.post_scan(scan)
    {posted, page}
  end

  defp unboxed_run(fun), do: Sandbox.unboxed_run(Repo, fun)

  defp concurrently(funs) do
    parent = self()

    tasks = Enum.map(funs, fn fun -> spawn_worker(parent, fun) end)

    for %Task{pid: pid} <- tasks do
      receive do
        {:ready, ^pid} -> :ok
      after
        10_000 -> flunk("concurrent worker did not start")
      end
    end

    for %Task{pid: pid} <- tasks, do: send(pid, :go)
    Enum.map(tasks, &Task.await(&1, 15_000))
  end

  # The advisory key Ledger takes for every Post and inclusion.
  @post_lock_key 0x43484154

  defp spawn_worker(parent, fun) do
    Task.async(fn -> unboxed_run(fn -> run_released(parent, fun) end) end)
  end

  defp run_released(parent, fun) do
    send(parent, {:ready, self()})

    receive do
      :go -> fun.()
    after
      10_000 -> raise "concurrent worker was not released"
    end
  end

  defp wait_for_post_lock(granted?) do
    Enum.reduce_while(1..200, :timeout, fn _attempt, _acc ->
      if post_lock_count(granted?) > 0 do
        {:halt, :ok}
      else
        Process.sleep(25)
        {:cont, :timeout}
      end
    end)
  end

  defp await_inclusion_settled(task) do
    Enum.reduce_while(1..200, :timeout, fn _attempt, _acc ->
      if post_lock_count(false) > 0 do
        {:halt, :waiting}
      else
        settled_inclusion_task(task)
      end
    end)
  end

  defp settled_inclusion_task(task) do
    case Task.yield(task, 0) do
      {:ok, result} ->
        {:halt, {:done, result}}

      {:exit, reason} ->
        {:halt, {:done, {:task_exit, reason}}}

      nil ->
        Process.sleep(25)
        {:cont, :timeout}
    end
  end

  defp post_lock_count(granted?) do
    %{rows: [[count]]} =
      Repo.query!(
        """
        select count(*) from pg_locks
        where locktype = 'advisory' and granted = $1 and classid = 0::oid and objid = $2::oid
          and database = (select oid from pg_database where datname = current_database())
        """,
        [granted?, @post_lock_key]
      )

    count
  end

  defp payment_count(scan_ids) do
    unboxed_run(fn ->
      Enum.reduce(scan_ids, 0, fn scan_id, total ->
        %{rows: [[count]]} =
          Repo.query!(
            "select count(*) from payments where row_id in (select r.id from scan_rows r join scan_pages p on p.id = r.page_id where p.scan_id = $1)",
            [scan_id]
          )

        total + count
      end)
    end)
  end

  defp balance_for(staff_sid), do: unboxed_run(fn -> Ledger.balance(staff_sid) end)

  defp cleanup_scans_and_staff(scan_ids, staff_sids) do
    unboxed_run(fn ->
      Enum.each(scan_ids, &delete_scan_records!/1)

      Enum.each(staff_sids, fn sid ->
        Repo.query!("delete from staff where sid = $1", [sid])
      end)
    end)
  end

  defp delete_scan_records!(scan_id) do
    rows =
      "select r.id from scan_rows r join scan_pages p on p.id = r.page_id where p.scan_id = $1"

    Repo.query!(
      "delete from blank_audit_logs where params->>'scan_id' = $1 or params->>'page_id' in (select id::text from scan_pages where scan_id = $2)",
      [Integer.to_string(scan_id), scan_id]
    )

    Repo.query!("delete from payments where row_id in (#{rows})", [scan_id])
    Repo.query!("delete from purchases where row_id in (#{rows})", [scan_id])
    Repo.query!("delete from cash_paid_box_reads where row_id in (#{rows})", [scan_id])

    Repo.query!(
      "delete from duplicate_flags where page_id in (select id from scan_pages where scan_id = $1) or matching_page_id in (select id from scan_pages where scan_id = $1)",
      [scan_id]
    )

    Repo.query!(
      "delete from scan_rows where page_id in (select id from scan_pages where scan_id = $1)",
      [scan_id]
    )

    Repo.query!("delete from scan_pages where scan_id = $1", [scan_id])
    Repo.query!("delete from scans where id = $1", [scan_id])
  end

  defp posted_scan(staff, amount) do
    reads = [page(1, [printed_row(1, staff.sid, boxes: [price_box(1, amount)])])]
    scan = scan_with(reads)
    {:ok, scan} = Ledger.ingest_scan(scan)
    {:ok, posted} = Ledger.post_scan(scan)
    purchase = Repo.one(from p in Purchase, where: p.number == 1)
    {posted, purchase}
  end

  defp admin_context do
    email = "ledger-admin-#{System.unique_integer([:positive])}@example.com"

    {:ok, user} =
      Blank.Accounts.register_user(%{email: email, password: "Str0ng!Passw0rd"})

    %AuditLog{user_id: user.id, actor_email: email, user_agent: "test"}
  end

  defp amounts(records),
    do: Enum.map(records, &(&1.amount |> Decimal.round(2) |> Decimal.to_string(:normal)))

  defp use_directory_adapter(adapter) do
    config = Application.fetch_env!(:chathams, Chathams.Directory)
    on_exit(fn -> Application.put_env(:chathams, Chathams.Directory, config) end)

    Application.put_env(:chathams, Chathams.Directory, Keyword.put(config, :adapter, adapter))
  end

  defp lookups_outside_transaction? do
    case directory_lookups() do
      [_ | _] = lookups ->
        Enum.all?(lookups, fn {_sid, in_transaction?} -> not in_transaction? end)

      [] ->
        false
    end
  end

  defp directory_lookups(acc \\ []) do
    receive do
      {:directory_lookup, sid, in_transaction?} ->
        directory_lookups([{sid, in_transaction?} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp forget_ingest!(scan_id) do
    rows =
      "select r.id from scan_rows r join scan_pages p on p.id = r.page_id where p.scan_id = $1"

    Repo.query!("delete from purchases where row_id in (#{rows})", [scan_id])
    Repo.query!("delete from cash_paid_box_reads where row_id in (#{rows})", [scan_id])

    Repo.query!(
      "delete from scan_rows where page_id in (select id from scan_pages where scan_id = $1)",
      [scan_id]
    )
  end

  ## Page read helpers

  defp three_price_boxes do
    [price_box(1, "1.00"), price_box(2, "2.00"), price_box(3, "3.00")]
  end

  defp matching_page_number(_scan, %{matching_page_id: id}) do
    Repo.get!(Chathams.Scans.Page, id).number
  end

  defp scan_with(reads, attrs \\ %{}) do
    scan = scan_fixture(Map.put_new(attrs, :status, "reading"))
    :ok = Scans.record_reading(scan, reads)
    Scans.get_scan_with_pages!(scan.id)
  end

  defp page(number, rows, opts \\ []) do
    %PageRead{
      number: number,
      status: Keyword.get(opts, :status, :ok),
      image: <<137, 80, 78, 71, number>>,
      width_px: 2480,
      height_px: 3508,
      dpi: 300,
      template: Chathams.Sheet.Template,
      template_version: 1,
      markers: [],
      rows: rows
    }
  end

  defp printed_row(number, sid, opts) do
    %RowRead{
      number: number,
      kind: :printed,
      sid: sid,
      sid_source: :qr_code,
      cells: [],
      boxes: Keyword.get(opts, :boxes, [])
    }
  end

  defp present_row(number, sid, opts) do
    %RowRead{
      number: number,
      kind: :blank,
      sid: sid,
      sid_source: :sid_cells,
      cells: Keyword.get(opts, :cells, cells(sid)),
      boxes: Keyword.get(opts, :boxes, [])
    }
  end

  defp cells(sid, score \\ 0.99) do
    sid
    |> String.graphemes()
    |> Enum.with_index(1)
    |> Enum.map(fn {char, position} ->
      %CellRead{position: position, char: char, score: score, crop: nil}
    end)
  end

  defp price_box(number, amount, opts \\ []) do
    box(:price_box, number, amount, opts)
  end

  defp cash_box(number, amount, opts \\ []) do
    box(:cash_paid_box, number, amount, opts)
  end

  defp box(kind, number, amount, opts) do
    score = Keyword.get(opts, :score, 0.99)

    characters =
      Keyword.get(
        opts,
        :characters,
        if(amount, do: [%{char: "1", score: score, x_px: 0}], else: [])
      )

    %BoxRead{
      kind: kind,
      number: number,
      amount: amount && Decimal.new(amount),
      characters: characters,
      score: score,
      cuts: Keyword.get(opts, :cuts, []),
      crop: Keyword.get(opts, :crop, if(amount || characters != [], do: <<1, 2, 3>>))
    }
  end
end
