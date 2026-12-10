defmodule NotebookWeb.DatabaseImportComponent do
  @moduledoc """
  A database page's import, as its editors bring a file's records in: a
  CSV (or tab- or semicolon-separated) file chosen, what each of its
  columns becomes (a field of the database, a new field of a type, or
  nothing: what its name and values say, to change), its first rows, and
  then the import, the same action as an agent's (`ImportRecords`). What
  it says after: the records added, the fields added, and the values left
  empty, which did not fit their field.

  The LiveView opens it (`open/0`).
  """
  use NotebookWeb, :live_component

  alias Notebook.Actions.ImportRecords
  alias Notebook.Databases

  @max_file 5_000_000
  @preview_rows 5

  @doc "Opens the panel, to choose a file."
  def open, do: send_update(__MODULE__, id: "database-import", open: true)

  @impl true
  def mount(socket) do
    {:ok,
     socket
     |> assign(open?: false, csv: nil, name: nil, preview: nil, choices: %{}, result: nil)
     |> assign(error: nil, date_order: "mdy")
     |> allow_upload(:csv,
       # Any file: a .tsv has no MIME type LiveView knows; its name is checked.
       accept: :any,
       max_file_size: @max_file,
       max_entries: 1,
       auto_upload: true,
       progress: &handle_progress/3
     )}
  end

  @impl true
  def update(%{open: true}, socket), do: {:ok, reset(socket, true)}
  def update(assigns, socket), do: {:ok, assign(socket, assigns)}

  defp reset(socket, open?),
    do:
      assign(socket,
        open?: open?,
        csv: nil,
        name: nil,
        preview: nil,
        choices: %{},
        result: nil,
        error: nil
      )

  # The file read as soon as it is chosen: what its columns become.
  defp handle_progress(:csv, %{done?: true} = entry, socket) do
    text = consume_uploaded_entry(socket, entry, fn %{path: path} -> {:ok, File.read!(path)} end)

    if String.downcase(Path.extname(entry.client_name)) in ~w(.csv .tsv .txt),
      do: {:noreply, socket |> assign(name: entry.client_name, csv: text) |> read_file()},
      else: {:noreply, assign(socket, error: "#{entry.client_name} is not a CSV file.")}
  end

  defp handle_progress(:csv, _entry, socket), do: {:noreply, socket}

  defp read_file(%{assigns: %{csv: csv}} = socket) do
    %{page: page, collection: collection, date_order: order} = socket.assigns

    case Databases.import_preview(page, collection, csv, date_order: date_order(order)) do
      {:ok, preview} -> assign(socket, preview: preview, choices: %{}, error: nil)
      {:error, message} -> assign(socket, preview: nil, error: message)
    end
  end

  defp date_order("dmy"), do: :dmy
  defp date_order(_order), do: :mdy

  @impl true
  def handle_event("close", _params, socket), do: {:noreply, reset(socket, false)}
  def handle_event("again", _params, socket), do: {:noreply, reset(socket, true)}
  def handle_event("validate", _params, socket), do: {:noreply, socket}

  # A column's choice changed: a field, a new field's type, or none; or
  # how its dates read.
  def handle_event("change", %{"import" => params}, socket) do
    socket =
      if params["date_order"] && params["date_order"] != socket.assigns.date_order,
        do: socket |> assign(date_order: params["date_order"]) |> read_file(),
        else: socket

    {:noreply,
     assign(socket, choices: Map.merge(socket.assigns.choices, params["columns"] || %{}))}
  end

  def handle_event("import", _params, socket) do
    %{page: page, csv: csv, preview: preview, choices: choices, date_order: order} =
      socket.assigns

    args = %{
      page_id: page.id,
      csv: csv,
      date_order: order,
      columns: for(column <- preview.columns, given = given(column, choices), do: given)
    }

    case NotebookWeb.Act.act(socket.assigns.scope, ImportRecords, args) do
      {:ok, %Issho.Action.Receipt{result: result}} ->
        send(self(), :database_changed)
        summary = ImportRecords.summary(result)
        {:noreply, assign(socket, result: summary, preview: nil, csv: nil, error: nil)}

      {:error, reason} ->
        {:noreply, assign(socket, error: Issho.Action.message(reason))}
    end
  end

  # What the person chose for a column, as the action takes it: nil for
  # what its name and values say.
  defp given(column, choices) do
    case choices[to_string(column["index"])] do
      %{"as" => "skip"} -> %{column: column["name"], skip: true}
      %{"as" => "field:" <> key} -> %{column: column["name"], field: key}
      %{"as" => "new", "type" => type} -> %{column: column["name"], type: type}
      _ -> nil
    end
  end

  # A column's choice as the form shows it: what the person chose, else
  # what its name and values say.
  defp as(column, choices) do
    case choices[to_string(column["index"])] do
      %{"as" => as} -> as
      _ -> guessed(column)
    end
  end

  defp guessed(%{"skip" => true}), do: "skip"
  defp guessed(%{"field" => key}) when is_binary(key), do: "field:" <> key
  defp guessed(_column), do: "new"

  defp new_type(column, choices) do
    case choices[to_string(column["index"])] do
      %{"type" => type} when type not in [nil, ""] -> type
      _ -> column["type"] || "text"
    end
  end

  defp samples(table, index) do
    table.rows
    |> Enum.map(&String.trim(Enum.at(&1, index, "")))
    |> Enum.reject(&(&1 == ""))
    |> Enum.take(3)
  end

  defp upload_error(:too_large), do: "larger than 5 MB"
  defp upload_error(:not_accepted), do: "not a CSV file"
  defp upload_error(:too_many_files), do: "one file at a time"
  defp upload_error(error), do: to_string(error)

  @impl true
  def render(assigns) do
    assigns = assign(assigns, preview_rows: @preview_rows)

    ~H"""
    <div id={@id}>
      <div :if={@open?} class="database-panel database-import" id="import-panel">
        <div class="database-panel-head">
          <p class="eyebrow">Import a file</p>
          <button type="button" class="copy-action" phx-click="close" phx-target={@myself}>
            Close
          </button>
        </div>

        <form
          :if={is_nil(@preview) and is_nil(@result)}
          id="import-upload-form"
          phx-change="validate"
          phx-submit="validate"
          phx-target={@myself}
        >
          <p class="field-hint">
            A CSV file, as a spreadsheet or Notion exports it: its first row names its columns. A column of a field's name fills that field; the others become new fields.
          </p>
          <label class="database-import-drop" phx-drop-target={@uploads.csv.ref}>
            <.icon name="hero-arrow-up-tray" class="size-5" />
            <span>Choose a file, or drop it here</span>
            <.live_file_input upload={@uploads.csv} class="sr-only" accept=".csv,.tsv,.txt" />
          </label>
          <p :for={entry <- @uploads.csv.entries} class="field-hint">
            {entry.client_name}
            <span :for={error <- upload_errors(@uploads.csv, entry)} class="field-error">
              · {upload_error(error)}
            </span>
          </p>
        </form>

        <.form
          :if={@preview}
          for={%{}}
          as={:import}
          id="import-form"
          phx-change="change"
          phx-submit="import"
          phx-target={@myself}
        >
          <p class="field-hint">
            {@name}: {length(@preview.table.rows)} {if length(@preview.table.rows) == 1,
              do: "record",
              else: "records"}. What each column becomes:
          </p>
          <table class="database-import-columns">
            <thead>
              <tr>
                <th scope="col">Column</th>
                <th scope="col">Its values</th>
                <th scope="col">Becomes</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={column <- @preview.columns} id={"import-column-#{column["index"]}"}>
                <th scope="row">{column["name"]}</th>
                <td class="database-import-samples">
                  {Enum.join(samples(@preview.table, column["index"]), " · ")}
                </td>
                <td>
                  <select
                    name={"import[columns][#{column["index"]}][as]"}
                    aria-label={"What #{column["name"]} becomes"}
                  >
                    <option value="new" selected={as(column, @choices) == "new"}>A new field</option>
                    <option
                      :for={field <- @collection.fields}
                      :if={not Cardbox.Type.system?(field.type) and field.type != "file"}
                      value={"field:" <> field.key}
                      selected={as(column, @choices) == "field:" <> field.key}
                    >
                      {field.name}
                    </option>
                    <option value="skip" selected={as(column, @choices) == "skip"}>
                      Leave it out
                    </option>
                  </select>
                  <select
                    :if={as(column, @choices) == "new"}
                    name={"import[columns][#{column["index"]}][type]"}
                    aria-label={"#{column["name"]}'s type"}
                  >
                    <option
                      :for={{type, name} <- Databases.import_types()}
                      value={type}
                      selected={new_type(column, @choices) == type}
                    >
                      {name}
                    </option>
                  </select>
                </td>
              </tr>
            </tbody>
          </table>

          <label class="database-setting">
            <span>Dates like 03/04/2026</span>
            <select name="import[date_order]">
              <option value="mdy" selected={@date_order == "mdy"}>Month first: March 4</option>
              <option value="dmy" selected={@date_order == "dmy"}>Day first: 3 April</option>
            </select>
          </label>

          <div class="database-import-preview">
            <table>
              <thead>
                <tr>
                  <th :for={header <- @preview.table.headers} scope="col">{header}</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={row <- Enum.take(@preview.table.rows, @preview_rows)}>
                  <td :for={value <- row}>{value}</td>
                </tr>
              </tbody>
            </table>
          </div>

          <p :if={@error} class="field-error" role="alert">{@error}</p>
          <div class="database-panel-actions">
            <button class="button button-primary" type="submit" phx-disable-with="Importing…">
              Import {length(@preview.table.rows)} {if length(@preview.table.rows) == 1,
                do: "record",
                else: "records"}
            </button>
            <button class="copy-action" type="button" phx-click="again" phx-target={@myself}>
              Another file
            </button>
          </div>
        </.form>

        <p :if={@error && is_nil(@preview)} class="field-error" role="alert">{@error}</p>

        <div :if={@result} id="import-result" role="status">
          <p>
            Imported {@result["imported"]} {if @result["imported"] == 1,
              do: "record",
              else: "records"}{if @result["fields_added"] != [],
              do: ", with the new fields #{Enum.join(@result["fields_added"], ", ")}"}.
          </p>
          <div :if={@result["left_empty_count"] > 0} class="database-import-skipped">
            <p class="field-hint">
              {@result["left_empty_count"]} {if @result["left_empty_count"] == 1,
                do: "value did not fit its field and was left empty",
                else: "values did not fit their fields and were left empty"}:
            </p>
            <ul>
              <li :for={skip <- @result["left_empty"]}>
                Row {skip["row"]}, {skip["column"]}: {skip["why"]}
              </li>
            </ul>
          </div>
          <div class="database-panel-actions">
            <button class="copy-action" type="button" phx-click="again" phx-target={@myself}>
              Import another file
            </button>
          </div>
        </div>
      </div>
    </div>
    """
  end
end
