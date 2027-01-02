defmodule ChathamsWeb.Admin.StaffCsvLive do
  @moduledoc """
  The admin staff CSV import page.

  An admin uploads a CSV file with the headers `sid`, `first_name`, `last_name`
  and `email`. The import is all or nothing: a failed row imports nothing and
  the page lists every failed row with its line number and reason.
  """

  use Blank.Web, :live_view
  use Blank.Authorization, :staff

  alias Chathams.Accounts
  alias Chathams.Accounts.Staff

  @max_file_size 5_000_000

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <.header>
      Import staff from CSV
      <:subtitle>
        Upload a CSV file with the headers sid, first_name, last_name and email.
      </:subtitle>
      <:actions>
        <.button navigate={@staff_url}>Back to staff</.button>
      </:actions>
    </.header>

    <form
      id="staff-csv-form"
      phx-change="validate"
      phx-submit="import"
      class="mt-6 flex flex-col gap-4"
    >
      <label
        for={@uploads.csv.ref}
        phx-drop-target={@uploads.csv.ref}
        class="relative cursor-pointer block w-full rounded-lg border-2 border-dashed border-gray-300 p-12 text-center"
      >
        <div :if={@uploads.csv.entries == []}>
          <.icon name="hero-arrow-up-tray" class="mx-auto h-12 w-12 text-base-content/40" />
          <p class="mb-2 text-sm">
            <span class="font-semibold">Click to upload</span> or drag and drop
          </p>
          <p class="text-xs">CSV</p>
        </div>
        <div :for={entry <- @uploads.csv.entries} class="flex items-center space-x-4">
          <.icon name="hero-document-chart-bar" class="w-12 h-12" />
          <p>{entry.client_name}</p>
        </div>
        <.live_file_input upload={@uploads.csv} class="sr-only" />
      </label>

      <p :if={@upload_error} id="csv-upload-error" class="text-sm text-error">
        {@upload_error}
      </p>

      <.button type="submit" variant="primary" disabled={@uploads.csv.entries == []}>
        Import staff
      </.button>
    </form>

    <section :if={@message} id="csv-result" class="mt-8 rounded-lg bg-base-200 p-4">
      <p id="csv-message">{@message}</p>
      <ul :if={@failed_rows != []} class="mt-2 list-disc pl-6">
        <li :for={{line, changeset} <- @failed_rows} id={"csv-error-#{line}"} class="text-error">
          Line {line}: {row_reason(changeset)}
        </li>
      </ul>
    </section>
    """
  end

  @impl Phoenix.LiveView
  def mount(_params, _session, socket) do
    socket =
      socket
      |> allow_upload(:csv, accept: ~w(.csv), max_entries: 1, max_file_size: @max_file_size)
      |> assign(:staff_url, Path.join(socket.assigns.path_prefix, "/staff"))
      |> assign(:upload_error, nil)
      |> assign(:message, nil)
      |> assign(:failed_rows, [])

    {:ok, attach_hook(socket, :staff_csv_active_link, :handle_params, &active_link/3)}
  end

  @impl Phoenix.LiveView
  def handle_event("validate", _params, socket) do
    {:noreply, assign(socket, :upload_error, entry_error(socket))}
  end

  @impl Phoenix.LiveView
  def handle_event("import", _params, socket) do
    case entry_error(socket) do
      nil -> import_uploaded(socket)
      error -> {:noreply, assign(socket, :upload_error, error)}
    end
  end

  defp import_uploaded(socket) do
    uploaded =
      consume_uploaded_entries(socket, :csv, fn %{path: path}, _entry ->
        case File.read(path) do
          {:ok, bytes} -> {:ok, bytes}
          {:error, _reason} -> :error
        end
      end)

    case uploaded do
      [bytes] when is_binary(bytes) -> show_result(socket, Accounts.import_staff_csv(bytes))
      [] -> {:noreply, put_flash(socket, :error, "Choose a CSV file to import.")}
    end
  end

  defp show_result(socket, {:ok, staff}) do
    message = "Imported #{count_text(length(staff), "staff member", "staff members")}."

    {:noreply,
     socket
     |> assign(:message, message)
     |> assign(:failed_rows, [])
     |> put_flash(:info, message)}
  end

  defp show_result(socket, {:error, [{_line, _changeset} | _] = failed_rows}) do
    message = "Nothing was imported. Fix these rows and upload the file again."

    {:noreply,
     socket
     |> assign(:message, message)
     |> assign(:failed_rows, failed_rows)
     |> put_flash(:error, message)}
  end

  defp show_result(socket, {:error, reason}) when is_atom(reason) do
    message = reason_message(reason)

    {:noreply,
     socket
     |> assign(:message, message)
     |> assign(:failed_rows, [])
     |> put_flash(:error, message)}
  end

  defp reason_message(:empty),
    do: "The file is empty or has only the header row. Nothing was imported."

  defp reason_message(:invalid_encoding),
    do: "The file is not valid UTF-8 text. Nothing was imported."

  defp reason_message(:missing_headers),
    do:
      "The file must have the headers sid, first_name, last_name and email. Nothing was imported."

  defp reason_message(:malformed_csv),
    do: "The file could not be read as CSV. Nothing was imported."

  defp entry_error(socket) do
    upload = socket.assigns.uploads.csv

    Enum.find_value(upload.entries ++ [:top], fn
      :top ->
        case upload_errors(upload) do
          [] -> nil
          [error | _] -> upload_error_message(error)
        end

      entry ->
        case upload_errors(upload, entry) do
          [] -> nil
          [error | _] -> upload_error_message(error)
        end
    end)
  end

  defp upload_error_message(:too_large), do: "The file is too large."
  defp upload_error_message(:not_accepted), do: "Choose a .csv file."
  defp upload_error_message(:too_many_files), do: "Choose one file."
  defp upload_error_message(_error), do: "The file could not be uploaded."

  defp active_link(_params, _url, socket) do
    link = Enum.find(socket.assigns.main_links, fn link -> link[:schema] == Staff end)
    {:cont, assign(socket, :active_link, link)}
  end

  defp row_reason(changeset) do
    Enum.map_join(changeset.errors, ", ", fn {field, {message, _opts}} ->
      "#{Phoenix.Naming.humanize(field)} #{message}"
    end)
  end

  defp count_text(1, singular, _plural), do: "1 #{singular}"
  defp count_text(count, _singular, plural), do: "#{count} #{plural}"
end
