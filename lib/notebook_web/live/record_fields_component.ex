defmodule NotebookWeb.RecordFieldsComponent do
  @moduledoc """
  On a record's page, of whatever kind: its database (a link back) and
  the record's fields, as its database's editors change them in place, a
  field at a time, through the same action as the table's
  (`UpdateRecords`). Its readers see the values.

  On a database's template, the values its new records start with, as
  its editors set them (`Databases.set_template_value/4`).

  The LiveView of the page follows the database's collection, and gives
  this its changes (`refresh/1`).
  """
  use NotebookWeb, :live_component

  alias Cardbox.{Card, Field, Type}
  alias Notebook.Cardbox.People
  alias Notebook.Databases

  @doc "Reads the record again (someone changed it)."
  def refresh(id \\ "record-fields"), do: send_update(__MODULE__, id: id, refresh: true)

  @impl true
  def update(%{refresh: true}, socket), do: {:ok, load(socket)}

  def update(assigns, socket),
    do: {:ok, socket |> assign(assigns) |> assign_new(:error, fn -> nil end) |> load()}

  defp load(%{assigns: %{page: page}} = socket) do
    case Databases.template_of(page) || Databases.record_of(page) do
      {database, collection} ->
        # Its values, read again: a template is a record to come.
        page = Notebook.Pages.fetch(page.id)
        record = %Cardbox.Record{data: page.template_values || %{}}
        socket |> assign(page: page, template?: true) |> loaded(database, collection, record)

      {database, collection, record} ->
        socket |> assign(template?: false) |> loaded(database, collection, record)

      nil ->
        assign(socket, database: nil, record: nil, template?: false)
    end
  end

  defp loaded(socket, database, collection, record) do
    assign(socket,
      database: database,
      collection: collection,
      record: record,
      titles: Card.titles(People, collection, [record]),
      people: Databases.people(database),
      can_edit?: Databases.editable?(socket.assigns.scope, database)
    )
  end

  @impl true
  def handle_event("change", %{"_target" => ["record", key]} = params, socket) do
    field = Cardbox.Collection.field(socket.assigns.collection, key)

    if field && editable?(field),
      do: save(socket, field, value(field, get_in(params, ["record", key]))),
      else: {:noreply, socket}
  end

  def handle_event("change", _params, socket), do: {:noreply, socket}

  # A template's value: its own, for the records to come.
  defp save(%{assigns: %{template?: true}} = socket, field, value) do
    %{scope: scope, page: page} = socket.assigns

    case Databases.set_template_value(scope, page, field.key, value) do
      {:ok, _template} -> {:noreply, socket |> assign(error: nil) |> load()}
      {:error, %Ecto.Changeset{}} -> {:noreply, assign(socket, error: "It could not be saved.")}
      {:error, reason} -> {:noreply, assign(socket, error: Issho.Action.message(reason))}
    end
  end

  # A field's new value: the same action as the table's.
  defp save(%{assigns: %{record: record}} = socket, field, value) do
    if value == record.data[field.key] do
      {:noreply, socket}
    else
      change = %{id: record.id, values: %{field.key => value}}
      args = %{page_id: socket.assigns.database.id, changes: [change]}

      case NotebookWeb.Act.act(socket.assigns.scope, Notebook.Actions.UpdateRecords, args) do
        {:ok, _receipt} -> {:noreply, socket |> assign(error: nil) |> load()}
        {:error, reason} -> {:noreply, assign(socket, error: Issho.Action.message(reason))}
      end
    end
  end

  # The value a field's input gives, as the record keeps it.
  defp value(_field, value) when value in [nil, ""], do: nil
  defp value(%Field{type: "checkbox"}, value), do: value == "true"

  defp value(%Field{type: type}, values)
       when type in ~w(multi_select person relation) and is_list(values) do
    case Enum.reject(values, &(&1 == "")) do
      [] -> nil
      ids -> ids
    end
  end

  defp value(%Field{type: "number"}, value) do
    case Float.parse(value) do
      {number, _rest} -> if number == trunc(number), do: trunc(number), else: number
      :error -> value
    end
  end

  defp value(_field, value), do: value

  # The fields the panel changes; the others it shows.
  defp editable?(%Field{type: type}),
    do:
      type in ~w(text url email phone number checkbox date select status multi_select person relation)

  defp time?(%Field{options: options}), do: options["time"] == true

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id}>
      <section :if={@record} class="record-of" aria-label="Its record">
        <div class="record-of-head">
          <.icon
            name={if @template?, do: "hero-document-duplicate", else: "hero-circle-stack"}
            class="size-4"
          />
          {if @template?, do: "A template of", else: "A record of"}
          <.link navigate={~p"/pages/#{@database}"} id="record-database">{@database.title}</.link>
        </div>
        <p :if={@template?} class="field-hint record-template-hint">
          A new record from it starts with the values below, and its page as a copy of this one.
        </p>
        <.form for={%{}} as={:record} id="record-fields-form" phx-change="change" phx-target={@myself}>
          <dl class="record-fields">
            <%= for field <- @collection.fields, not Type.system?(field.type) do %>
              <dt id={"record-label-#{field.key}"}>
                <.icon
                  name={NotebookWeb.DatabaseFieldsComponent.type_icon(field.type)}
                  class="size-4"
                />
                {field.name}
              </dt>
              <dd id={"record-field-#{field.key}"}>
                <.field_input
                  :if={@can_edit? and editable?(field)}
                  field={field}
                  value={@record.data[field.key]}
                  people={@people}
                  titles={@titles}
                  scope={@scope}
                />
                <.field_value
                  :if={not @can_edit? or not editable?(field)}
                  field={field}
                  record={@record}
                  collection={@collection}
                  people={@people}
                  titles={@titles}
                />
              </dd>
            <% end %>
          </dl>
        </.form>
        <p :if={@error} class="field-error" role="alert">{@error}</p>
      </section>
    </div>
    """
  end

  attr :field, Field, required: true
  attr :value, :any, default: nil
  attr :people, :list, required: true
  attr :titles, :map, default: %{}
  attr :scope, :any, default: nil

  defp field_input(%{field: %Field{type: "checkbox"}} = assigns) do
    ~H"""
    <input type="hidden" name={"record[#{@field.key}]"} value="false" />
    <input
      type="checkbox"
      name={"record[#{@field.key}]"}
      value="true"
      checked={@value == true}
      aria-label={@field.name}
    />
    """
  end

  defp field_input(%{field: %Field{type: type}} = assigns) when type in ~w(select status) do
    ~H"""
    <select name={"record[#{@field.key}]"} aria-label={@field.name}>
      <option value="">—</option>
      <option
        :for={choice <- Field.choices(@field)}
        value={choice["id"]}
        selected={@value == choice["id"]}
      >
        {choice["name"]}
      </option>
    </select>
    """
  end

  defp field_input(%{field: %Field{type: "multi_select"}} = assigns) do
    assigns = assign(assigns, :chosen, List.wrap(assigns.value))

    ~H"""
    <input type="hidden" name={"record[#{@field.key}][]"} value="" />
    <label :for={choice <- Field.choices(@field)} class="record-choice">
      <input
        type="checkbox"
        name={"record[#{@field.key}][]"}
        value={choice["id"]}
        checked={choice["id"] in @chosen}
        class="sr-only"
      />
      <span
        class={["cardbox-choice", choice["id"] not in @chosen && "is-off"]}
        data-color={choice["color"]}
      >
        {choice["name"]}
      </span>
    </label>
    <span :if={Field.choices(@field) == []} class="record-empty">No options yet</span>
    """
  end

  # Several people: each to tick, as a multi-select's choices.
  defp field_input(%{field: %Field{type: "person", options: %{"multiple" => true}}} = assigns) do
    assigns = assign(assigns, :chosen, List.wrap(assigns.value))

    ~H"""
    <input type="hidden" name={"record[#{@field.key}][]"} value="" />
    <label :for={person <- @people} class="record-choice">
      <input
        type="checkbox"
        name={"record[#{@field.key}][]"}
        value={person.id}
        checked={person.id in @chosen}
        class="sr-only"
      />
      <span class={["cardbox-choice", person.id not in @chosen && "is-off"]}>{person.name}</span>
    </label>
    <span :if={@people == []} class="record-empty">No one to pick</span>
    """
  end

  # The records it links to, and a search of its database for others
  # (Cardbox's picker: one linked changes the form, as a box ticked).
  defp field_input(%{field: %Field{type: "relation"}} = assigns) do
    ids = List.wrap(assigns.value)

    assigns =
      assign(assigns, :linked, Enum.map(ids, &{&1, Map.get(assigns.titles, &1, "##{&1}")}))

    ~H"""
    <.live_component
      module={Cardbox.RelationPicker}
      id={"record-relation-#{@field.key}"}
      cardbox={People}
      actor={@scope}
      field={@field}
      name={"record[#{@field.key}]"}
      linked={@linked}
      label_id={"record-label-#{@field.key}"}
    />
    """
  end

  defp field_input(%{field: %Field{type: "person"}} = assigns) do
    ~H"""
    <select name={"record[#{@field.key}]"} aria-label={@field.name}>
      <option value="">—</option>
      <option :for={person <- @people} value={person.id} selected={@value == person.id}>
        {person.name}
      </option>
    </select>
    """
  end

  defp field_input(%{field: %Field{type: "date"}} = assigns) do
    ~H"""
    <input
      type={if time?(@field), do: "datetime-local", else: "date"}
      name={"record[#{@field.key}]"}
      value={@value}
      aria-label={@field.name}
    />
    """
  end

  defp field_input(%{field: %Field{type: "number"}} = assigns) do
    assigns = assign(assigns, unit: unit(assigns.field))

    ~H"""
    <input
      type="number"
      step="any"
      name={"record[#{@field.key}]"}
      value={@value}
      aria-label={@field.name}
      placeholder="Empty"
      phx-debounce="blur"
    />
    <span :if={@unit} class="record-unit">{@unit}</span>
    """
  end

  defp field_input(assigns) do
    ~H"""
    <input
      data-1p-ignore
      type={input_type(@field.type)}
      name={"record[#{@field.key}]"}
      value={@value}
      aria-label={@field.name}
      placeholder="Empty"
      phx-debounce="blur"
    />
    """
  end

  defp input_type("url"), do: "url"
  defp input_type("email"), do: "email"
  defp input_type("phone"), do: "tel"
  defp input_type(_type), do: "text"

  attr :field, Field, required: true
  attr :record, :any, required: true
  attr :collection, :any, required: true
  attr :people, :list, required: true
  attr :titles, :map, default: %{}

  defp field_value(%{field: %Field{type: "file"}} = assigns) do
    assigns = assign(assigns, files: assigns.record.data[assigns.field.key] || [])

    ~H"""
    <a :for={file <- @files} href={file["url"]} class="cardbox-file" target="_blank" rel="noopener">
      {file["name"]}
    </a>
    <span :if={@files == []} class="record-empty">Empty</span>
    """
  end

  defp field_value(%{field: %Field{type: type}} = assigns)
       when type in ~w(select status multi_select) do
    chosen = List.wrap(assigns.record.data[assigns.field.key])

    assigns =
      assign(assigns,
        chosen: chosen,
        shown: Enum.filter(Field.choices(assigns.field), &(&1["id"] in chosen))
      )

    ~H"""
    <span
      :for={choice <- @shown}
      class="cardbox-choice"
      data-color={choice["color"]}
    >
      {choice["name"]}
    </span>
    <span :if={@chosen == []} class="record-empty">Empty</span>
    """
  end

  defp field_value(assigns) do
    assigns = assign(assigns, text: text(assigns))

    ~H"""
    <span :if={@text not in [nil, ""]}>{@text}</span>
    <span :if={@text in [nil, ""]} class="record-empty">Empty</span>
    """
  end

  # A value as words: a box ticked or not, the others as a card has them
  # (people by name, a relation's titles, a number in its unit).
  defp text(%{field: %Field{type: "checkbox"} = field, record: record}),
    do: if(record.data[field.key], do: "Yes", else: "No")

  defp text(%{field: field, record: record, collection: collection} = assigns) do
    case Card.values(collection, [field.key], record,
           people: assigns.people,
           titles: assigns.titles
         ) do
      [{_field, text}] -> text
      [] -> nil
    end
  end

  # What a number is in: a percent number is the percentage (50 is 50%),
  # money its currency.
  defp unit(%Field{options: %{"format" => "percent"}}), do: "%"
  defp unit(%Field{options: %{"format" => "currency", "currency" => code}}), do: code
  defp unit(_field), do: nil
end
