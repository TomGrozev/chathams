defmodule ChathamsWeb.PortalComponents do
  @moduledoc """
  Markup the staff portal pages share: amounts, balances, box crops and the
  sum that takes one collection from the balance before it to the balance
  after it.

  A balance below zero is a credit and reads "Credit $2.00", never "-$2.00".
  """
  use Phoenix.Component

  alias Chathams.Ledger.CollectionHistory

  @doc """
  Formats an amount as dollars with two places, without a sign.
  """
  @spec money(Decimal.t()) :: String.t()
  def money(%Decimal{} = amount) do
    "$" <> (amount |> Decimal.abs() |> Decimal.round(2) |> Decimal.to_string(:normal))
  end

  @doc """
  Says a balance as an amount: "$4.20", "Credit $2.00" or "$0.00".
  """
  @spec balance_text(Decimal.t()) :: String.t()
  def balance_text(%Decimal{} = balance) do
    if credit?(balance), do: "Credit " <> money(balance), else: money(balance)
  end

  @doc """
  True when a balance is a credit.
  """
  @spec credit?(Decimal.t()) :: boolean()
  def credit?(%Decimal{} = balance), do: Decimal.compare(balance, 0) == :lt

  @doc """
  Counts purchases in words: "1 purchase", "3 purchases".
  """
  @spec purchase_count([term()]) :: String.t()
  def purchase_count([_one]), do: "1 purchase"
  def purchase_count(purchases) when is_list(purchases), do: "#{length(purchases)} purchases"

  @doc """
  Pairs each history entry, newest first as `Chathams.Ledger.staff_history/1`
  returns them, with the balance brought forward into it: the closing balance
  of the entry before it, or zero for the first.

  A collection with none of the person's records is not in the history, and
  the balance does not change across it, so the older neighbour's closing
  balance is the right starting point.
  """
  @spec with_brought_forward([CollectionHistory.t()]) ::
          [{CollectionHistory.t(), Decimal.t()}]
  def with_brought_forward(history) when is_list(history) do
    openings =
      history
      |> Enum.drop(1)
      |> Enum.map(& &1.closing_balance)
      |> Kernel.++([Decimal.new("0.00")])

    Enum.zip(history, openings)
  end

  @doc """
  Renders the sum for one collection: the balance brought forward, plus what
  was bought, less what was paid, with any adjustment, giving the balance
  after it.
  """
  attr :entry, CollectionHistory, required: true, doc: "the collection the sum is for"
  attr :brought_forward, Decimal, required: true, doc: "the balance before this collection"
  attr :rest, :global, doc: "attributes for the list, such as an id"

  @spec collection_sum(map()) :: Phoenix.LiveView.Rendered.t()
  def collection_sum(assigns) do
    assigns =
      assign(assigns,
        bought: total(assigns.entry.purchases),
        paid: total(assigns.entry.payments),
        adjusted: total(assigns.entry.adjustments)
      )

    ~H"""
    <dl class="pt-sum" {@rest}>
      <div class="pt-sum-line">
        <dt>Brought forward</dt>
        <dd>{balance_text(@brought_forward)}</dd>
      </div>
      <div class="pt-sum-line" data-role="bought">
        <dt>Bought</dt>
        <dd><span class="pt-op" aria-hidden="true">+</span>{money(@bought)}</dd>
      </div>
      <div :if={@entry.payments != []} class="pt-sum-line is-paid" data-role="paid">
        <dt>Paid</dt>
        <dd><span class="pt-op" aria-hidden="true">−</span>{money(@paid)}</dd>
      </div>
      <div :if={!Decimal.eq?(@adjusted, 0)} class="pt-sum-line" data-role="adjusted">
        <dt>Adjusted</dt>
        <dd><span class="pt-op" aria-hidden="true">{sign(@adjusted)}</span>{money(@adjusted)}</dd>
      </div>
      <div class="pt-sum-line is-result" data-role="closing">
        <dt>{closing_label(@entry)}</dt>
        <dd>{balance_text(@entry.closing_balance)}</dd>
      </div>
    </dl>
    """
  end

  @doc """
  Renders an amount as the page's display figure, the dollar sign set small.
  """
  attr :amount, Decimal, required: true, doc: "the amount, shown without a sign"
  attr :class, :any, default: nil, doc: "classes added to the figure's own"
  attr :rest, :global, doc: "attributes for the figure, such as an id"

  @spec display_amount(map()) :: Phoenix.LiveView.Rendered.t()
  def display_amount(assigns) do
    assigns = assign(assigns, :digits, String.trim_leading(money(assigns.amount), "$"))

    ~H"""
    <p class={["pt-display", @class]} {@rest}><span class="pt-display-sign">$</span>{@digits}</p>
    """
  end

  @doc """
  Renders one price box as scanned, or a note when its image is gone.
  """
  attr :src, :string, default: nil, doc: "a data URI of the box crop, nil when missing"

  @spec box_crop(map()) :: Phoenix.LiveView.Rendered.t()
  def box_crop(%{src: nil} = assigns) do
    ~H"""
    <span class="pt-crop is-missing">No image</span>
    """
  end

  def box_crop(assigns) do
    ~H"""
    <span class="pt-crop"><img src={@src} alt="" /></span>
    """
  end

  defp total(records),
    do: Enum.reduce(records, Decimal.new("0.00"), &Decimal.add(&1.amount, &2))

  defp sign(amount), do: if(Decimal.negative?(amount), do: "−", else: "+")

  defp closing_label(%CollectionHistory{collected_on: nil}), do: "Balance now"
  defp closing_label(%CollectionHistory{}), do: "Balance after"
end
