defmodule Chathams.Claims do
  @moduledoc """
  Payment claims: a staff member says they paid by bank transfer, and an admin
  confirms or rejects it.

  A claim changes no balance. Confirming creates the bank transfer payment in
  `Chathams.Ledger`, so the one balance query sees it. The claim keeps what
  the staff member claimed; the payment holds the confirmed amount and date.
  A claim is never edited: its staff member cancels it while it is pending, and
  an admin confirms or rejects it once.
  """

  import Ecto.Query, warn: false

  alias Blank.Audit
  alias Blank.Audit.AuditLog
  alias Chathams.Accounts.Staff
  alias Chathams.Claims.PaymentClaim
  alias Chathams.Clock
  alias Chathams.Ledger
  alias Chathams.Repo

  @doc """
  Lists every claim for the admin pages, newest first, with the staff member
  loaded.
  """
  @spec list_claims() :: [PaymentClaim.t()]
  def list_claims do
    Repo.all(
      from(c in PaymentClaim,
        order_by: [desc: c.inserted_at, desc: c.id],
        preload: [:staff]
      )
    )
  end

  @doc """
  Lists one staff member's claims, newest first.
  """
  @spec list_claims(Staff.t() | String.t()) :: [PaymentClaim.t()]
  def list_claims(staff_or_sid) do
    sid = sid_of(staff_or_sid)

    Repo.all(
      from(c in PaymentClaim,
        where: c.staff_sid == ^sid,
        order_by: [desc: c.inserted_at, desc: c.id]
      )
    )
  end

  @doc """
  Gets a claim, raising when it does not exist.
  """
  @spec get_claim!(integer() | String.t()) :: PaymentClaim.t()
  def get_claim!(id), do: Repo.get!(PaymentClaim, id)

  @doc """
  Counts every pending claim across staff, for the admin home page.
  """
  @spec count_pending() :: non_neg_integer()
  def count_pending do
    Repo.aggregate(from(c in PaymentClaim, where: c.status == "pending"), :count)
  end

  @doc """
  Sums every staff member's pending claims, one entry per staff member with
  a pending claim.

  The reminder test subtracts this from the balance, so a staff member who
  has already claimed a transfer is not reminded for it.
  """
  @spec pending_totals() :: %{String.t() => Decimal.t()}
  def pending_totals do
    Repo.all(
      from(c in PaymentClaim,
        where: c.status == "pending",
        group_by: c.staff_sid,
        select: {c.staff_sid, sum(c.amount)}
      )
    )
    |> Map.new()
  end

  @doc """
  Lists one staff member's pending claims, oldest paid date first.

  The admin payment form uses this to offer a claim for a hand-recorded bank
  transfer, so the same transfer is not counted twice.
  """
  @spec pending_claims(Staff.t() | String.t()) :: [PaymentClaim.t()]
  def pending_claims(staff_or_sid) do
    sid = sid_of(staff_or_sid)

    Repo.all(
      from(c in PaymentClaim,
        where: c.staff_sid == ^sid and c.status == "pending",
        order_by: [asc: c.paid_on, asc: c.id]
      )
    )
  end

  @doc """
  Creates a pending payment claim.

  `attrs` holds `:amount`, `:paid_on` (defaults to today) and an optional
  `:note`. The amount may be zero or above the balance: a claim in advance is
  allowed. An sid that matches no staff member, a negative or missing amount,
  or a note over 500 characters returns a changeset error and writes nothing.
  """
  @spec create_claim(Staff.t() | String.t(), map()) ::
          {:ok, PaymentClaim.t()} | {:error, Ecto.Changeset.t()}
  def create_claim(staff_or_sid, attrs) do
    with {:ok, staff} <- fetch_staff(staff_or_sid) do
      case date_or_today(attr(attrs, :paid_on)) do
        {:ok, paid_on} ->
          PaymentClaim.new_changeset(staff.sid, %{
            amount: attr(attrs, :amount),
            paid_on: paid_on,
            note: attr(attrs, :note)
          })
          |> Repo.insert()

        {:error, :invalid_date} ->
          # Keeps the submitted form values so the portal can show the error
          # beside the date and leave what the staff member typed in place.
          {:error, invalid_for(PaymentClaim, :paid_on, "must be a date", submitted_params(attrs))}
      end
    end
  end

  @doc """
  Cancels one of a staff member's own pending claims.

  A claim that belongs to someone else returns `{:error, :not_found}`; one
  already decided or cancelled returns `{:error, :not_pending}`.
  """
  @spec cancel_claim(Staff.t() | String.t(), PaymentClaim.t() | integer() | String.t()) ::
          {:ok, PaymentClaim.t()} | {:error, :not_found | :not_pending}
  def cancel_claim(staff_or_sid, claim_or_id) do
    sid = sid_of(staff_or_sid)
    id = id_of(claim_or_id)

    Repo.transaction(fn ->
      claim =
        Repo.one(
          from(c in PaymentClaim,
            where: c.id == ^id and c.staff_sid == ^sid,
            lock: "FOR UPDATE"
          )
        ) || Repo.rollback(:not_found)

      unless claim.status == "pending", do: Repo.rollback(:not_pending)

      claim
      |> PaymentClaim.decision_changeset("cancelled")
      |> Repo.update!()
    end)
  end

  @doc """
  Confirms a pending claim and creates its bank transfer payment.

  `attrs` may hold `:amount` and `:received_on`; each defaults to the claimed
  amount or paid date, so an admin corrects the values to match the bank
  statement. The payment is a normal ledger payment, linked to the claim.

  A claim that is no longer pending returns `{:error, :not_pending}` and
  creates nothing, so two confirmations cannot count one transfer twice.
  """
  @spec confirm_claim(PaymentClaim.t() | integer() | String.t(), map(), keyword()) ::
          {:ok, PaymentClaim.t()}
          | {:error, :not_found | :not_pending | Ecto.Changeset.t()}
  def confirm_claim(claim_or_id, attrs \\ %{}, opts \\ []) do
    audit_context = Keyword.get(opts, :audit_context, AuditLog.system())
    id = id_of(claim_or_id)

    Repo.transaction(fn ->
      claim = lock_pending_claim(id)
      amount = present(attr(attrs, :amount)) || claim.amount
      received_on = present(attr(attrs, :received_on)) || claim.paid_on

      payment =
        case Ledger.record_payment(
               %{
                 staff_sid: claim.staff_sid,
                 amount: amount,
                 method: "bank_transfer",
                 received_on: received_on,
                 payment_claim_id: claim.id
               },
               audit_context: audit_context
             ) do
          {:ok, payment} -> payment
          {:error, changeset} -> Repo.rollback(changeset)
        end

      confirmed =
        claim
        |> PaymentClaim.decision_changeset("confirmed")
        |> Repo.update!()

      Audit.log!(audit_context, "app.payment_claim_confirmed", %{
        claim_id: confirmed.id,
        payment_id: payment.id,
        staff_sid: confirmed.staff_sid,
        amount: Decimal.to_string(payment.amount),
        received_on: Date.to_iso8601(payment.received_on)
      })

      confirmed
    end)
  end

  @doc """
  Rejects a pending claim with a reason the staff member sees.

  The reason is trimmed and required: an empty one returns a changeset error
  and changes nothing. A claim that is no longer pending returns
  `{:error, :not_pending}`.
  """
  @spec reject_claim(PaymentClaim.t() | integer() | String.t(), String.t() | nil, keyword()) ::
          {:ok, PaymentClaim.t()}
          | {:error, :not_found | :not_pending | Ecto.Changeset.t()}
  def reject_claim(claim_or_id, reason, opts \\ []) do
    audit_context = Keyword.get(opts, :audit_context, AuditLog.system())
    id = id_of(claim_or_id)
    reason = trim_reason(reason)

    Repo.transaction(fn ->
      claim = lock_pending_claim(id)

      rejected =
        case claim
             |> PaymentClaim.decision_changeset("rejected", reason)
             |> Repo.update() do
          {:ok, rejected} -> rejected
          {:error, changeset} -> Repo.rollback(changeset)
        end

      Audit.log!(audit_context, "app.payment_claim_rejected", %{
        claim_id: rejected.id,
        staff_sid: rejected.staff_sid,
        amount: Decimal.to_string(rejected.amount),
        reason: rejected.rejection_reason
      })

      rejected
    end)
  end

  defp lock_pending_claim(id) do
    claim =
      Repo.one(from(c in PaymentClaim, where: c.id == ^id, lock: "FOR UPDATE")) ||
        Repo.rollback(:not_found)

    unless claim.status == "pending", do: Repo.rollback(:not_pending)

    claim
  end

  defp fetch_staff(%Staff{} = staff), do: {:ok, staff}

  defp fetch_staff(sid) when is_binary(sid) do
    case Repo.get(Staff, Staff.normalize_sid(sid)) do
      nil -> {:error, invalid_for(PaymentClaim, :staff_sid, "does not match a staff member")}
      staff -> {:ok, staff}
    end
  end

  defp fetch_staff(_sid) do
    {:error, invalid_for(PaymentClaim, :staff_sid, "does not match a staff member")}
  end

  defp date_or_today(nil), do: {:ok, Clock.today()}
  defp date_or_today(%Date{} = date), do: {:ok, date}

  defp date_or_today(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> {:ok, date}
      {:error, _reason} when value == "" -> {:ok, Clock.today()}
      {:error, _reason} -> {:error, :invalid_date}
    end
  end

  defp date_or_today(_value) do
    {:error, :invalid_date}
  end

  defp attr(attrs, key) when is_map(attrs) do
    case Map.fetch(attrs, key) do
      {:ok, value} -> value
      :error -> Map.get(attrs, Atom.to_string(key))
    end
  end

  defp trim_reason(reason) when is_binary(reason), do: String.trim(reason)
  defp trim_reason(reason), do: reason

  defp present(nil), do: nil

  defp present(value) when is_binary(value),
    do: if(String.trim(value) == "", do: nil, else: value)

  defp present(value), do: value

  defp sid_of(%Staff{sid: sid}), do: sid
  defp sid_of(sid) when is_binary(sid), do: Staff.normalize_sid(sid)

  defp id_of(%PaymentClaim{id: id}), do: id
  defp id_of(id) when is_integer(id), do: id

  defp id_of(id) when is_binary(id) do
    case Integer.parse(id) do
      {id, ""} -> id
      _ -> -1
    end
  end

  defp submitted_params(attrs) when is_map(attrs) do
    for key <- [:amount, :paid_on, :note], into: %{} do
      {Atom.to_string(key), attr(attrs, key)}
    end
  end

  defp invalid_for(schema, field, message, params \\ %{}) do
    %Ecto.Changeset{data: struct(schema), params: params, action: :insert}
    |> Ecto.Changeset.add_error(field, message)
  end
end
