defmodule ChathamsWeb.Fields.MultilineText do
  @moduledoc """
  Admin text field for text that may hold line breaks.

  The form edits it in a textarea, and the display keeps the line breaks the
  admin typed.
  """

  use Blank.Field

  @impl true
  def render_display(assigns) do
    ~H"""
    <span class="whitespace-pre-line">{@value}</span>
    """
  end

  @impl true
  def render_form(assigns) do
    ~H"""
    <div>
      <.input
        field={@field}
        type="textarea"
        rows="4"
        label={@definition.label}
        disabled={@definition.readonly}
      />
    </div>
    """
  end
end
