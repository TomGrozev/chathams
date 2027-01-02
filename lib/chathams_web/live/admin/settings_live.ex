defmodule ChathamsWeb.Admin.SettingsLive do
  @moduledoc false

  alias Chathams.Accounts
  alias Chathams.Settings
  alias Chathams.Settings.Setting
  alias Chathams.Sheet

  use Blank.AdminPage,
    schema: Setting,
    name: "settings",
    plural_name: "Chathams settings",
    icon: "hero-cog-6-tooth",
    index_fields: [
      :review_threshold,
      :duplicate_min_filled_boxes,
      :duplicate_match_share,
      :scan_retention_days,
      :reminder_limit,
      :updated_at
    ],
    edit_fields: [
      :review_threshold,
      :duplicate_min_filled_boxes,
      :duplicate_match_share,
      :scan_retention_days,
      :reminder_limit,
      :reminder_interval_weeks,
      :reminder_weekday,
      :reminders_enabled,
      :reminders_before_firm,
      :reminder_text_normal,
      :reminder_text_firm,
      :bank_details,
      :email_sender,
      :sheet_title,
      :sheet_tagline,
      :sheet_instruction_1_lead,
      :sheet_instruction_1_body,
      :sheet_instruction_2_lead,
      :sheet_instruction_2_body,
      :sheet_instruction_3_lead,
      :sheet_instruction_3_body,
      :sheet_instruction_4_lead,
      :sheet_instruction_4_body,
      :sheet_purchases_heading,
      :sheet_cash_paid_heading,
      :sheet_blank_row_instruction,
      :sheet_footer_line_1,
      :sheet_footer_line_2,
      :sheet_portal_address,
      :not_staff_text
    ]

  defoverridable render: 1, handle_event: 3

  # The settings table holds one row: deleting it loses every saved value and
  # the next mount replaces it with defaults.
  @impl Phoenix.LiveView
  def handle_event("delete", _params, socket), do: {:noreply, socket}

  def handle_event(event, params, socket), do: super(event, params, socket)

  @impl Phoenix.LiveView
  def render(%{live_action: :index} = assigns) do
    assigns = assign(assigns, :edit_path, Path.join(assigns.active_link.url, "1/edit"))

    ~H"""
    <.header>
      {Phoenix.Naming.humanize(@plural_name)}
      <:actions>
        <.button patch={@edit_path} variant="primary">
          <.icon name="hero-pencil-square" class="h-5 w-5 mr-2" /> Edit settings
        </.button>
      </:actions>
    </.header>

    <.page_table
      id={"#{@name}-table"}
      filter_fields={@filter_fields}
      async_result={@items}
      plural_name={@plural_name}
      rows={@streams.items}
      meta={@meta}
      path={@active_link.url}
    >
      <:col :let={{_, item}} :for={{field, field_def} <- @fields} field_def={field_def}>
        <.field_list
          id={"items-#{Map.get(item, :id)}"}
          definition={field_def}
          value={Map.get(item, field)}
          schema={@schema}
          time_zone={@time_zone}
          path_prefix={@path_prefix}
        />
      </:col>
    </.page_table>
    """
  end

  def render(%{live_action: :edit} = assigns) do
    assigns =
      assigns
      |> assign(:preview_settings, preview_settings(assigns))
      |> assign(:preview_pages, preview_pages())

    ~H"""
    {Blank.AdminPage.admin_edit(assigns)}

    <section id="sheet-preview" class="mt-8">
      <.header>
        Ledger sheet preview
        <:subtitle>The sheet as it will print with the text above.</:subtitle>
      </.header>
      <div class="ledger-preview">
        <ChathamsWeb.SheetComponents.ledger_sheet
          pages={@preview_pages}
          settings={@preview_settings}
          id="settings-sheet-preview"
        />
      </div>
    </section>
    """
  end

  def render(assigns), do: Blank.AdminPage.render(assigns)

  # Staff can fill the first page, and the blank row instruction prints only on
  # a blank row.
  defp preview_pages do
    first_page = Accounts.list_staff() |> Sheet.pages() |> Enum.take(1)
    first_page ++ [Sheet.blank_page()]
  end

  defp preview_settings(assigns) do
    params =
      case assigns[:form] do
        %Phoenix.HTML.Form{params: %{"item_params" => %{} = inner}} -> inner
        %Phoenix.HTML.Form{params: %{} = params} -> params
        _ -> %{}
      end

    sheet_fields = Map.new(Setting.__schema__(:fields), &{Atom.to_string(&1), &1})

    overrides =
      for {key, value} <- params,
          field = sheet_fields[key],
          is_binary(value),
          into: %{} do
        {field, value}
      end

    base = assigns[:item] || Settings.default()
    struct(Setting, Map.merge(Map.from_struct(base), overrides))
  end

  @impl Blank.AdminPage
  def admin_hook(:mount, _params, socket) do
    Settings.ensure_exists!()
    socket
  end
end
