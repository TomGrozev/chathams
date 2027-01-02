defmodule ChathamsWeb.Admin.DirectoryLive do
  @moduledoc """
  The admin Directory import page.

  An admin searches the Directory by name or sid, ticks the people to add and
  imports them in one step. Hand-created staff keep their "not in Directory"
  mark until an import links them.
  """

  use Blank.Web, :live_view
  use Blank.Authorization, :staff

  alias Chathams.Accounts
  alias Chathams.Accounts.Staff
  alias Chathams.Directory

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <.header>
      Import staff from the Directory
      <:subtitle>Search by name or sid, tick the people to add, then import them.</:subtitle>
      <:actions>
        <.button navigate={@staff_url}>Back to staff</.button>
      </:actions>
    </.header>

    <form id="directory-search-form" phx-change="search" class="mt-8">
      <.input
        type="search"
        name="query"
        id="directory-query"
        value={@query}
        label="Name or sid"
        placeholder="Name or sid"
      />
    </form>

    <p :if={@search_error} id="directory-error" class="mt-4 text-sm text-error">
      {@search_error}
    </p>

    <form id="directory-results-form" phx-change="select" class="mt-6">
      <div id="directory-results" class="space-y-2">
        <label
          :for={entry <- @results}
          id={"directory-result-#{entry.sid}"}
          class="flex items-center gap-3 rounded-lg bg-base-200 p-3"
        >
          <input
            type="checkbox"
            name="sids[]"
            value={entry.sid}
            checked={MapSet.member?(@selected, entry.sid)}
            class="checkbox checkbox-sm"
          />
          <span class="font-semibold">{entry.first_name} {entry.last_name}</span>
          <span class="text-sm">{entry.sid}</span>
          <span class="text-sm">{entry.email}</span>
        </label>
      </div>
      <p :if={@query != "" and @results == [] and is_nil(@search_error)} id="directory-empty">
        No matches.
      </p>
    </form>

    <div class="mt-6 flex items-center gap-4">
      <.button id="directory-import" phx-click="import" disabled={MapSet.size(@selected) == 0}>
        Import selected
      </.button>
      <span class="text-sm">{MapSet.size(@selected)} selected</span>
    </div>

    <p :if={@summary} id="directory-summary" class="mt-4 rounded-lg bg-base-200 p-4">
      {summary_text(@summary)}
    </p>
    """
  end

  @impl Phoenix.LiveView
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:query, "")
      |> assign(:results, [])
      |> assign(:selected, MapSet.new())
      |> assign(:search_error, nil)
      |> assign(:summary, nil)
      |> assign(:staff_url, Path.join(socket.assigns.path_prefix, "/staff"))

    {:ok, attach_hook(socket, :directory_active_link, :handle_params, &active_link/3)}
  end

  @impl Phoenix.LiveView
  def handle_event("search", params, socket) do
    query = params |> Map.get("query", "") |> String.trim()

    {results, search_error} = search(query)

    {:noreply,
     socket
     |> assign(:query, query)
     |> assign(:results, results)
     |> assign(:selected, MapSet.new())
     |> assign(:search_error, search_error)}
  end

  @impl Phoenix.LiveView
  def handle_event("select", params, socket) do
    selected = params |> Map.get("sids", []) |> MapSet.new()
    {:noreply, assign(socket, :selected, selected)}
  end

  @impl Phoenix.LiveView
  def handle_event("import", _params, socket) do
    entries =
      Enum.filter(socket.assigns.results, &MapSet.member?(socket.assigns.selected, &1.sid))

    case entries do
      [] ->
        {:noreply, put_flash(socket, :error, "Select at least one person to import.")}

      entries ->
        summary = Accounts.import_directory_staff(entries)

        {:noreply,
         socket
         |> assign(:selected, MapSet.new())
         |> assign(:summary, summary)
         |> put_flash(:info, summary_text(summary))}
    end
  end

  defp search(""), do: {[], nil}

  defp search(query) do
    case Directory.search(query) do
      {:ok, entries} -> {entries, nil}
      {:error, reason} -> {[], "The Directory could not be searched: #{inspect(reason)}"}
    end
  end

  defp active_link(_params, _url, socket) do
    link = Enum.find(socket.assigns.main_links, fn link -> link[:schema] == Staff end)
    {:cont, assign(socket, :active_link, link)}
  end

  defp summary_text(summary) do
    parts =
      [
        imported_text(summary.imported),
        linked_text(summary.linked),
        skipped_text(summary.skipped),
        error_text(summary.errors)
      ]
      |> Enum.reject(&is_nil/1)

    case parts do
      [] -> "Nothing imported."
      parts -> Enum.join(parts, " ")
    end
  end

  defp imported_text([]), do: nil

  defp imported_text(staff) do
    "Imported #{count_text(length(staff), "staff member", "staff members")}."
  end

  defp linked_text([]), do: nil

  defp linked_text(staff) do
    "Linked #{count_text(length(staff), "existing staff record", "existing staff records")}."
  end

  defp skipped_text([]), do: nil

  defp skipped_text(sids) do
    "Skipped #{count_text(length(sids), "sid", "sids")} already in the Directory: #{Enum.join(sids, ", ")}."
  end

  defp error_text([]), do: nil

  defp error_text(errors) do
    sids = Enum.map(errors, fn {sid, _changeset} -> sid end)

    "Could not import #{count_text(length(sids), "staff member", "staff members")}: #{Enum.join(sids, ", ")}."
  end

  defp count_text(1, singular, _plural), do: "1 #{singular}"
  defp count_text(count, _singular, plural), do: "#{count} #{plural}"
end
