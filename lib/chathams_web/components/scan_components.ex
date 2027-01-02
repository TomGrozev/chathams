defmodule ChathamsWeb.ScanComponents do
  @moduledoc """
  Scan markup shared by the scan page and the review screen.
  """

  use ChathamsWeb, :html

  @doc """
  Says that a scan's files were deleted after the retention period, and that
  its records and balances stay.

  The scan page and the review screen both show it, so the wording lives once.
  """
  attr :scan, :map, required: true, doc: "the scan whose files expired"
  attr :id, :string, required: true, doc: "the element id for the notice"
  attr :class, :any, default: nil, doc: "extra classes on the notice"
  attr :rest, :global

  @spec files_expired(map()) :: Phoenix.LiveView.Rendered.t()
  def files_expired(assigns) do
    ~H"""
    <div id={@id} class={["alert alert-info", @class]} {@rest}>
      {expired_message(@scan)}
    </div>
    """
  end

  defp expired_message(%{files_expired_at: nil}) do
    "The scan files were deleted after the retention period. The records and balances stay."
  end

  defp expired_message(%{files_expired_at: expired_at}) do
    date = Calendar.strftime(expired_at, "%Y-%m-%d")

    "The scan files were deleted on #{date} after the retention period. The records and balances stay."
  end
end
