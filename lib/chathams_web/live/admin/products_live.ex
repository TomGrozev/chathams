defmodule ChathamsWeb.Admin.ProductsLive do
  @moduledoc """
  The products admin page.

  Saving goes through `Chathams.Products`, so Blank's `product.create` and
  `product.update` entries are written as usual and a changed price also
  writes an `app.product_price_changed` entry with the old and new price.

  The new and edit forms add a photo field. Blank's form template has no slot
  for it, so this page renders the same form with the photo field inside.
  """

  alias Chathams.Products
  alias Chathams.Products.Product

  use Blank.AdminPage,
    schema: Product,
    icon: "hero-shopping-bag",
    index_fields: [:name, :price, :category, :available],
    show_fields: [:name, :price, :category, :available, :inserted_at, :updated_at],
    edit_fields: [:name, :price, :category, :available],
    index_buttons: [
      import: nil,
      print: [
        icon: "hero-printer",
        text: "Print poster",
        action: :navigate,
        path: "/admin/poster"
      ]
    ]

  @max_image_size 10_000_000

  defoverridable render: 1, handle_params: 3, handle_event: 3

  @impl Phoenix.LiveView
  def render(%{live_action: action} = assigns) when action in [:new, :edit] do
    {action, actioning} = assigns.form_btn

    assigns =
      assign(assigns,
        image_errors: image_errors(assigns.uploads.image),
        action_text: action,
        actioning_text: actioning
      )

    ~H"""
    <div>
      <.header>
        {Phoenix.Naming.humanize(@name)} {@item_name}
        <:subtitle>Use this form to create an {@name}.</:subtitle>
      </.header>

      <.simple_form
        :let={f}
        for={@form}
        as={:item_params}
        id={"#{@name}-form"}
        phx-change="validate"
        phx-submit="save"
      >
        <.field_form
          :for={{field, field_def} <- @fields}
          field={f[field]}
          definition={field_def}
          schema={@schema}
          repo={@repo}
          time_zone={@time_zone}
          path_prefix={@path_prefix}
        />

        <fieldset id="product-photo" class="fieldset">
          <legend class="fieldset-legend">Photo</legend>
          <div class="flex flex-wrap items-center gap-4">
            <.live_img_preview
              :for={entry <- @uploads.image.entries}
              entry={entry}
              class="size-24 rounded-lg object-cover"
            />
            <img
              :if={@photo_src && @uploads.image.entries == []}
              id="product-photo-current"
              src={@photo_src}
              alt={"Photo of #{@item.name}"}
              class="size-24 rounded-lg object-cover"
            />
            <.live_file_input upload={@uploads.image} id="product-image" class="file-input" />
          </div>
          <p class="label">
            A JPEG, PNG or WebP photo for the staff price list. It is saved with the product.
          </p>
          <.error :for={error <- @image_errors}>{image_error(error)}</.error>
        </fieldset>

        <:actions>
          <.button phx-disable-with={"#{@actioning_text} #{@name}..."} class="btn btn-primary w-full">
            {@action_text} {@name}
          </.button>
        </:actions>
      </.simple_form>

      <.button
        :if={@photo_src}
        id="remove-product-photo"
        type="button"
        phx-click="remove_image"
        class="btn btn-ghost mt-4"
      >
        Remove photo
      </.button>
    </div>
    """
  end

  def render(assigns), do: Blank.AdminPage.render(assigns)

  # Reads the stored photo once per page, not on every form change.
  @impl Phoenix.LiveView
  def handle_params(params, url, socket) do
    {:noreply, socket} = Blank.AdminPage.handle_params(params, url, socket)
    {:noreply, assign(socket, :photo_src, photo_src(socket.assigns[:item]))}
  end

  @impl Phoenix.LiveView
  def handle_event("save", %{"item_params" => attrs}, socket) do
    # Check the fields first, so a typo does not use up the chosen photo.
    changeset = Products.change_product(socket.assigns.item, attrs)

    if changeset.valid? do
      save(socket, socket.assigns.live_action, attrs)
    else
      {:noreply, assign(socket, form: to_form(%{changeset | action: :validate}))}
    end
  end

  def handle_event("remove_image", _params, socket) do
    %{item: item, audit_context: audit_context} = socket.assigns

    case Products.remove_image(Products.get_product!(item.id), audit_context) do
      {:ok, item} ->
        {:noreply,
         socket
         |> assign(item: item, photo_src: nil)
         |> put_flash(:info, "Photo removed")}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "The photo could not be removed. Try again.")}
    end
  end

  def handle_event(event, params, socket) do
    Blank.AdminPage.handle_event(event, params, socket)
  end

  @impl Blank.AdminPage
  def admin_hook(:mount, _params, socket) do
    socket
    |> assign(:photo_src, nil)
    |> allow_upload(:image,
      accept: ~w(.jpg .jpeg .png .webp),
      max_entries: 1,
      max_file_size: @max_image_size
    )
  end

  def admin_hook(_type, _params, socket), do: socket

  defp save(socket, action, attrs) do
    case persist(action, socket.assigns, attrs) do
      {:ok, product} ->
        socket =
          socket
          |> put_flash(:info, "Product #{saved(action)} successfully")
          |> store_photo(product)

        {:noreply, push_patch(socket, to: socket.assigns.active_link.url)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: to_form(changeset))}
    end
  end

  defp persist(:new, %{audit_context: audit_context}, attrs),
    do: Products.create_product(attrs, audit_context)

  defp persist(:edit, %{item: item, audit_context: audit_context}, attrs),
    do: Products.update_product(item, attrs, audit_context)

  defp saved(:new), do: "created"
  defp saved(:edit), do: "updated"

  defp store_photo(socket, product) do
    uploads =
      consume_uploaded_entries(socket, :image, fn %{path: path}, _entry ->
        {:ok, File.read(path)}
      end)

    case uploads do
      [] -> socket
      [{:ok, bytes}] -> put_photo(socket, product, bytes)
      [{:error, _reason}] -> photo_failed(socket, "the upload could not be read. Try again")
    end
  end

  defp put_photo(socket, product, bytes) do
    product = Products.get_product!(product.id)

    case Products.put_image(product, bytes, socket.assigns.audit_context) do
      {:ok, _product} -> socket
      {:error, :not_an_image} -> photo_failed(socket, "it is not an image we can read")
      {:error, _reason} -> photo_failed(socket, "it could not be stored. Try again")
    end
  end

  defp photo_failed(socket, why),
    do: put_flash(socket, :error, "The product was saved without the photo: #{why}.")

  # Blank loads the item with the form's fields only, so photo work reloads
  # the whole product to see its image key.
  defp photo_src(%Product{id: id}) when not is_nil(id) do
    case Products.image(Products.get_product!(id)) do
      {:ok, jpeg} -> "data:image/jpeg;base64," <> Base.encode64(jpeg)
      {:error, _reason} -> nil
    end
  end

  defp photo_src(_item), do: nil

  defp image_errors(upload) do
    upload_errors(upload) ++ Enum.flat_map(upload.entries, &upload_errors(upload, &1))
  end

  defp image_error(:too_large), do: "The photo is larger than 10 MB."
  defp image_error(:not_accepted), do: "Choose a JPEG, PNG or WebP photo."
  defp image_error(:too_many_files), do: "Choose one photo."
  defp image_error(_error), do: "The photo could not be uploaded."
end
