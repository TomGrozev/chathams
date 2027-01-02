defmodule ChathamsWeb.Admin.ScanLive do
  @moduledoc """
  The admin scan page: upload a PDF and watch each scan through reading.

  The list shows every scan with its state. Reading runs in the background, so
  the page subscribes to scan changes and re-reads the list when one moves on.
  A failed reading shows its error with Retry and Delete; a scan still reading
  shows Retry only when no read job is live, so an admin can restart a read
  lost with the app. An unposted scan can be deleted with its records and
  files; a posted one cannot.
  """

  use Blank.Web, :live_view
  use Blank.Authorization, :scan

  alias Chathams.Clock
  alias Chathams.Ledger
  alias Chathams.Scans

  on_mount {__MODULE__, :active_link}

  @max_file_size 50_000_000

  @doc false
  @spec on_mount(atom(), map(), map(), Phoenix.LiveView.Socket.t()) ::
          {:cont, Phoenix.LiveView.Socket.t()}
  def on_mount(:active_link, _params, _session, socket) do
    # Blank.Nav only assigns an active link for registered admin pages. This
    # route is a LiveView inside the admin block, so give the layout a keyless
    # link after Blank's own hook runs.
    {:cont,
     attach_hook(socket, :scan_active_link, :handle_params, fn _params, _uri, socket ->
       {:cont, assign(socket, :active_link, %{key: :scans})}
     end)}
  end

  @impl Phoenix.LiveView
  def mount(_params, _session, socket) do
    if connected?(socket), do: Scans.subscribe()

    socket =
      socket
      |> allow_upload(:pdf,
        accept: ~w(.pdf application/pdf),
        max_entries: 1,
        max_file_size: @max_file_size
      )
      |> assign(:duplicate, nil)
      |> assign(:warning, nil)
      |> assign(:scan, nil)
      |> assign(:upload_error, nil)
      |> assign(:form, to_form(%{"collected_on" => Clock.today()}, as: :scan))
      |> assign(:reading_scan_ids, Scans.reading_scan_ids())
      |> stream(:scans, Scans.list_scans())

    {:ok, socket}
  end

  @impl Phoenix.LiveView
  def handle_params(%{"id" => id}, _url, socket) do
    case Integer.parse(id) do
      {scan_id, ""} ->
        {:noreply,
         socket
         |> assign(:reading_scan_ids, Scans.reading_scan_ids())
         |> assign(:scan, Scans.get_scan_with_pages!(scan_id))}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_params(_params, _url, socket), do: {:noreply, socket}

  @impl Phoenix.LiveView
  def handle_event("validate-upload", %{"scan" => attrs}, socket) do
    {:noreply,
     socket
     |> assign(:form, to_form(attrs, as: :scan))
     |> assign(:upload_error, nil)}
  end

  def handle_event("upload", %{"scan" => %{"collected_on" => collected_on}}, socket) do
    case Date.from_iso8601(collected_on) do
      {:ok, date} ->
        upload(socket, date)

      {:error, _} ->
        {:noreply, assign(socket, :upload_error, "Choose a collection date.")}
    end
  end

  def handle_event("retry", %{"id" => id}, socket) do
    scan = Scans.get_scan!(String.to_integer(id))

    case Scans.retry_scan(scan) do
      {:ok, _scan} ->
        {:noreply, refresh(socket)}

      {:error, :not_failed} ->
        {:noreply, put_flash(socket, :error, "Only a failed scan can be retried.")}

      {:error, :still_reading} ->
        {:noreply,
         socket
         |> refresh()
         |> put_flash(
           :error,
           "This scan is still being read. If the app was restarted, it will be picked up again within two hours."
         )}

      {:error, :not_found} ->
        {:noreply, refresh(socket)}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    scan = Scans.get_scan!(String.to_integer(id))

    case Scans.delete_scan(scan) do
      {:ok, _scan} ->
        socket = refresh(socket)
        {:noreply, maybe_leave_show(socket)}

      {:error, :posted} ->
        {:noreply,
         put_flash(socket, :error, "Posted scans cannot be deleted; exclude their pages instead.")}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "The scan could not be deleted. Try again.")}
    end
  end

  @impl Phoenix.LiveView
  def handle_info({:scan_changed, _id}, socket), do: {:noreply, refresh(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}

  defp upload(socket, collected_on) do
    uploaded =
      consume_uploaded_entries(socket, :pdf, fn %{path: path}, entry ->
        case File.read(path) do
          {:ok, bytes} -> {:ok, {entry.client_name, bytes}}
          {:error, _reason} -> :error
        end
      end)

    case uploaded do
      [{name, pdf}] ->
        attrs = %{"collected_on" => collected_on, "original_file_name" => name}

        case Scans.upload_scan(attrs, pdf, socket.assigns.audit_context) do
          {:ok, scan} ->
            socket =
              socket
              |> refresh()
              |> assign(:duplicate, nil)
              |> assign(:upload_error, nil)
              |> assign(:warning, Scans.collection_warning(scan))

            {:noreply, put_flash(socket, :info, "Scan uploaded. Reading has started.")}

          {:error, {:duplicate, existing}} ->
            {:noreply, assign(socket, :duplicate, existing)}

          {:error, %Ecto.Changeset{} = changeset} ->
            {:noreply, assign(socket, :upload_error, changeset_message(changeset))}

          {:error, {:storage, _reason}} ->
            {:noreply, assign(socket, :upload_error, "The scan file could not be stored.")}
        end

      _ ->
        {:noreply, assign(socket, :upload_error, "Choose a PDF file.")}
    end
  end

  defp changeset_message(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, _opts} -> message end)
    |> Enum.map_join(", ", fn {field, messages} -> "#{field} #{Enum.join(messages, ", ")}" end)
  end

  defp refresh(socket) do
    socket
    |> assign(:reading_scan_ids, Scans.reading_scan_ids())
    |> stream(:scans, Scans.list_scans(), reset: true)
    |> refresh_scan()
  end

  defp refresh_scan(%{assigns: %{scan: %{id: id}}} = socket) do
    case Scans.get_scan(id) do
      nil -> assign(socket, :scan, nil)
      scan -> assign(socket, :scan, Scans.get_scan_with_pages!(scan.id))
    end
  end

  defp refresh_scan(socket), do: socket

  defp maybe_leave_show(%{assigns: %{live_action: :show}} = socket) do
    push_navigate(socket, to: Path.join(socket.assigns.path_prefix, "/scans"))
  end

  defp maybe_leave_show(socket), do: socket

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <.header>
      Scans
      <:subtitle>Upload a scan PDF and follow it through reading.</:subtitle>
    </.header>

    <section id="scan-upload" class="mt-8 rounded-xl bg-base-200 p-6">
      <h2 class="text-lg font-semibold">Upload a scan</h2>

      <.form
        for={@form}
        id="scan-upload-form"
        phx-submit="upload"
        phx-change="validate-upload"
        class="mt-4 flex flex-wrap items-end gap-4"
      >
        <div class="flex flex-col gap-1">
          <label for="scan-pdf" class="text-sm font-medium">Scan PDF</label>
          <.live_file_input upload={@uploads.pdf} id="scan-pdf" class="file-input" />
        </div>

        <.input
          field={@form[:collected_on]}
          type="date"
          id="scan-collected-on"
          label="Collection date"
        />

        <.button id="scan-upload-button" type="submit" variant="primary">Upload scan</.button>
      </.form>

      <p :if={@upload_error} id="scan-upload-error" class="mt-4 text-sm text-error">
        {@upload_error}
      </p>

      <p :if={@warning} id="scan-collection-warning" class="mt-4 text-sm text-error">
        {@warning}
      </p>

      <p :if={@duplicate} id="scan-duplicate" class="mt-4 text-sm text-error">
        This file was already uploaded.
        <.link
          navigate={Path.join(@path_prefix, "/scans/#{@duplicate.id}")}
          id="scan-duplicate-link"
          class="link font-semibold"
        >
          Open the existing scan
        </.link>
      </p>
    </section>

    <%= if @live_action == :show and @scan do %>
      <section id={"scan-#{@scan.id}"} class="mt-8 rounded-xl bg-base-200 p-6">
        <h2 class="text-lg font-semibold">{@scan.original_file_name}</h2>
        <dl class="mt-4 grid grid-cols-2 gap-2 text-sm">
          <dt class="font-medium">Collection date</dt>
          <dd id="scan-collected-on-value">{@scan.collected_on}</dd>
          <dt class="font-medium">Uploaded at</dt>
          <dd>{Calendar.strftime(@scan.uploaded_at, "%Y-%m-%d %H:%M:%S UTC")}</dd>
          <dt class="font-medium">Pages</dt>
          <dd id="scan-page-count">{@scan.page_count || "reading"}</dd>
          <dt class="font-medium">Status</dt>
          <dd><.scan_status scan={@scan} /></dd>
        </dl>

        <ChathamsWeb.ScanComponents.files_expired
          :if={@scan.status == "expired"}
          scan={@scan}
          id="scan-expired"
          class="mt-4 text-sm"
        />

        <div :if={@scan.status == "failed"} id="scan-failure" class="mt-4">
          <p class="text-sm text-error">{@scan.read_error}</p>
        </div>

        <div
          :if={not Ledger.posted?(@scan)}
          id="scan-actions"
          class="mt-4 flex gap-2"
        >
          <button
            :if={retry_available?(@scan, @reading_scan_ids)}
            id="scan-retry"
            phx-click="retry"
            phx-value-id={@scan.id}
            class="btn btn-sm"
          >
            Retry
          </button>
          <button
            id="scan-delete"
            phx-click="delete"
            phx-value-id={@scan.id}
            class="btn btn-sm btn-error"
          >
            Delete
          </button>
        </div>

        <div :if={Ledger.posted?(@scan)} class="mt-4 flex flex-wrap gap-x-5 gap-y-2">
          <.link
            navigate={Path.join(@path_prefix, "/scans/#{@scan.id}/corrections")}
            id="scan-corrections"
            class="link font-semibold"
          >
            Correct a posted amount
          </.link>
          <.link
            navigate={Path.join(@path_prefix, "/scans/#{@scan.id}/review")}
            id="scan-posted-pages"
            class="link font-semibold"
          >
            View pages or include an excluded page
          </.link>
        </div>

        <div :if={@scan.status == "in_review"} class="mt-4 text-sm">
          Reading is finished.
          <.link
            navigate={Path.join(@path_prefix, "/scans/#{@scan.id}/review")}
            id="scan-review-link"
            class="link font-semibold"
          >
            Review the scan
          </.link>
        </div>
      </section>
    <% else %>
      <section class="mt-8">
        <h2 class="text-lg font-semibold">All scans</h2>
        <div id="scans" phx-update="stream" class="mt-4 space-y-3">
          <p id="scans-empty" class="hidden only:block text-sm text-gray-400">No scans yet.</p>

          <div
            :for={{dom_id, scan} <- @streams.scans}
            id={dom_id}
            class="rounded-xl bg-base-200 p-4"
          >
            <div class="flex flex-wrap items-center justify-between gap-3">
              <div>
                <.link
                  navigate={Path.join(@path_prefix, "/scans/#{scan.id}")}
                  class="font-semibold link"
                >
                  {scan.original_file_name}
                </.link>
                <p class="text-sm">Collected {scan.collected_on}</p>
              </div>
              <.scan_status scan={scan} />
            </div>

            <p :if={scan.status == "reading"} id={"scan-reading-#{scan.id}"} class="mt-2">
              <progress class="progress progress-primary w-full"></progress>
              <span class="text-sm">Reading the pages...</span>
            </p>

            <div :if={scan.status == "failed"} id={"scan-failure-#{scan.id}"} class="mt-2">
              <p class="text-sm text-error">{scan.read_error}</p>
            </div>

            <div
              :if={scan.status in ["failed", "reading", "in_review"]}
              class="mt-2 flex gap-2"
            >
              <button
                :if={retry_available?(scan, @reading_scan_ids)}
                id={"scan-retry-#{scan.id}"}
                phx-click="retry"
                phx-value-id={scan.id}
                class="btn btn-sm"
              >
                Retry
              </button>
              <button
                id={"scan-delete-#{scan.id}"}
                phx-click="delete"
                phx-value-id={scan.id}
                class="btn btn-sm btn-error"
              >
                Delete
              </button>
            </div>
          </div>
        </div>
      </section>
    <% end %>
    """
  end

  defp retry_available?(%{status: "failed"}, _reading_scan_ids), do: true

  defp retry_available?(%{status: "reading", id: id}, reading_scan_ids),
    do: not MapSet.member?(reading_scan_ids, id)

  defp retry_available?(_scan, _reading_scan_ids), do: false

  attr :scan, :map, required: true

  defp scan_status(assigns) do
    ~H"""
    <span
      id={"scan-status-#{@scan.id}"}
      class={[
        "badge",
        @scan.status == "failed" && "badge-error",
        @scan.status == "posted" && "badge-success",
        @scan.status == "expired" && "badge-ghost"
      ]}
    >
      {status_text(@scan.status)}
    </span>
    """
  end

  defp status_text("reading"), do: "Reading"
  defp status_text("in_review"), do: "In review"
  defp status_text("posted"), do: "Posted"
  defp status_text("expired"), do: "Expired"
  defp status_text("failed"), do: "Reading failed"
  defp status_text(status), do: status
end
