defmodule Chathams.Reminders.Email do
  @moduledoc """
  Builds the reminder email with Swoosh.

  The body holds the balance, the purchases of the last collection, each
  pending claim, the bank details and a link to the staff portal. It is plain
  text, so a staff member reads exactly the amounts the app holds.
  """

  import Swoosh.Email

  alias Chathams.Accounts.Staff
  alias Chathams.Claims.PaymentClaim
  alias Chathams.Settings

  @type content :: %{
          staff: Staff.t(),
          level: :normal | :firm,
          text: String.t(),
          balance: Decimal.t(),
          last_collection_total: Decimal.t(),
          claims: [PaymentClaim.t()],
          bank_details: String.t(),
          portal_url: String.t()
        }

  @doc """
  Returns the reminder email for one staff member.
  """
  @spec reminder(content()) :: Swoosh.Email.t()
  def reminder(%{staff: staff, level: level, text: text} = content) do
    new()
    |> to({full_name(staff), staff.email})
    |> from(Settings.get(:email_sender))
    |> subject(subject(level))
    |> text_body(body(content, text))
  end

  defp subject(:firm), do: "Your Chathams balance needs attention"
  defp subject(:normal), do: "Your Chathams balance"

  defp body(content, text) do
    """
    Hello #{content.staff.first_name},

    #{text}

    Balance: #{money(content.balance)}
    Last collection: #{money(content.last_collection_total)}
    Pending claims: #{claims(content.claims)}

    #{content.bank_details}

    See your balance and your claims: #{content.portal_url}
    """
    |> String.trim_trailing()
    |> Kernel.<>("\n")
  end

  defp claims([]), do: "none"

  defp claims(claims) do
    lines =
      Enum.map(claims, fn claim ->
        "\n  #{money(claim.amount)} claimed on #{date(claim.paid_on)}"
      end)

    Enum.join(lines)
  end

  defp full_name(%Staff{first_name: first_name, last_name: last_name}),
    do: String.trim("#{first_name} #{last_name}")

  defp money(%Decimal{} = amount), do: "$" <> Decimal.to_string(amount, :normal)

  defp date(%Date{} = date), do: Calendar.strftime(date, "%-d %B %Y")
end
