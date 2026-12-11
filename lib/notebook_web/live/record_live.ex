defmodule NotebookWeb.RecordLive do
  @moduledoc """
  A database record's page, opened from its record (a table's row menu, a
  board's card, a calendar's day): the page it has, or, for the database's
  editors, a new one of the kind they choose (a text, a board, a table or
  a database), titled as the record (`Notebook.Databases.open_record/4`),
  or a copy of one of the database's templates
  (`Notebook.Databases.record_page_from_template/4`).
  """
  use NotebookWeb, :live_view

  alias Notebook.{Databases, Pages}

  @kinds [
    {"text", "Text", "hero-document-text", "Write about it, with images, files and embeds."},
    {"board", "Board", "hero-squares-2x2", "Notes and arrows, to sketch it out."},
    {"table", "Table", "hero-table-cells", "Rows to edit as a spreadsheet."},
    {"database", "Database", "hero-circle-stack", "Records of its own, with their fields."}
  ]

  @impl true
  def mount(%{"id" => id, "record_id" => record_id}, _session, socket) do
    scope = socket.assigns.current_scope
    database = Pages.get!(scope, id)
    collection = Databases.collection(database)
    record = collection && Notebook.Cardbox.get(collection, String.to_integer(record_id))

    cond do
      record == nil ->
        {:ok,
         socket
         |> put_flash(:error, "That record is gone.")
         |> push_navigate(to: ~p"/pages/#{database}")}

      page = Databases.record_page(database, record.id) ->
        {:ok, open(socket, database, record.id, page.kind)}

      true ->
        {:ok,
         assign(socket,
           page_title: Databases.record_title(collection, record),
           database: database,
           record: record,
           title: Databases.record_title(collection, record),
           can_edit?: Databases.editable?(scope, database),
           kinds: @kinds,
           templates: Databases.templates(database)
         )}
    end
  end

  @impl true
  def handle_event("open", %{"kind" => kind}, socket) when kind in ~w(text board table database),
    do: {:noreply, open(socket, socket.assigns.database, socket.assigns.record.id, kind)}

  def handle_event("template", %{"id" => id}, socket) do
    %{current_scope: scope, database: database, record: record} = socket.assigns

    case Databases.template(database, id) do
      nil ->
        {:noreply, put_flash(socket, :error, "That template is gone.")}

      template ->
        result = Databases.record_page_from_template(scope, database, record.id, template)
        {:noreply, opened(socket, database, result)}
    end
  end

  defp open(socket, database, record_id, kind),
    do:
      opened(
        socket,
        database,
        Databases.open_record(socket.assigns.current_scope, database, record_id, kind)
      )

  defp opened(socket, database, result) do
    case result do
      {:ok, page} ->
        push_navigate(socket, to: ~p"/pages/#{page}")

      {:error, message} when is_binary(message) ->
        socket |> put_flash(:error, message) |> push_navigate(to: ~p"/pages/#{database}")

      {:error, _reason} ->
        socket
        |> put_flash(:error, "That record's page could not be made.")
        |> push_navigate(to: ~p"/pages/#{database}")
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="notebook-shell notebook-with-sidebar">
      <.sidebar tree={@tree} chime={@chime} shared={@shared} current={nil} />
      <main class="notebook-main">
        <div class="flash-area"><Layouts.flash_group flash={@flash} /></div>
        <div :if={assigns[:record]} class="space-view record-new">
          <.link navigate={~p"/pages/#{@database}"} class="record-back">
            <.icon name="hero-arrow-left" class="size-4" /> {@database.title}
          </.link>
          <div class="page-heading">
            <p class="eyebrow">A record of {@database.title}</p>
            <h1>{@title}</h1>
            <p :if={@can_edit?}>
              It has no page yet. A record's page is any page: what kind should this one be?
            </p>
            <p :if={not @can_edit?}>Nothing is written about this record yet.</p>
          </div>
          <div :if={@can_edit?} class="record-kinds" id="record-kinds">
            <button
              :for={{kind, name, icon, hint} <- @kinds}
              type="button"
              class="record-kind"
              id={"record-kind-#{kind}"}
              phx-click="open"
              phx-value-kind={kind}
            >
              <.icon name={icon} class="size-6" />
              <strong>{name}</strong>
              <span>{hint}</span>
            </button>
          </div>
          <div :if={@can_edit? and @templates != []} class="record-templates" id="record-templates">
            <p>Or a copy of one of its templates:</p>
            <button
              :for={template <- @templates}
              type="button"
              class="record-kind"
              id={"record-template-#{template.id}"}
              phx-click="template"
              phx-value-id={template.id}
            >
              <.icon name="hero-document-duplicate" class="size-6" />
              <strong>{template.title}</strong>
            </button>
          </div>
        </div>
      </main>
    </div>
    """
  end
end
