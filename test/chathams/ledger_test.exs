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
          from(p in Purchase,
            where: p.row_id == ^hd(Scans.get_scan_with_pages!(posted.id).pages).id
          )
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

      assert newest.period == %Chathams.Ledger.Period{
               from: ~D[2026-10-01],
               through: ~D[2026-10-15]
             }

      assert length(newest.scans) == 2

      assert oldest.collected_on == ~D[2026-10-01]
      assert oldest.period == %Chathams.Ledger.Period{from: nil, through: ~D[2026-10-01]}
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

      assert [_, log] = Audit.list_all(where: [action: "app.adjustment_recorded"])
      assert log.params["staff_sid"] == staff.sid
      assert log.params["amount"] == "3.00"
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

  ## Page read helpers

  defp three_price_boxes do
    [price_box(1, "1.00"), price_box(2, "2.00"), price_box(3, "3.00")]
  end

  defp matching_page_number(_scan, %{matching_page_id: id}) do
    Repo.get!(Chathams.Scans.Page, id).number
  end

  defp scan_with(reads, attrs \\ %{}) do
    scan = scan_fixture(attrs)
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
    characters = Keyword.get(opts, :characters, [%{char: "1", score: score, x_px: 0}])

    %BoxRead{
      kind: kind,
      number: number,
      amount: amount && Decimal.new(amount),
      characters: characters,
      score: score,
      cuts: Keyword.get(opts, :cuts, []),
      crop: <<1, 2, 3>>
    }
  end
end
