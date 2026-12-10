defmodule NotebookWeb.DatabaseFieldsComponent do
  @moduledoc """
  A database page's fields, as its editors change them: the list of its
  fields, a new field's form, and a field's own form to rename it, change
  its type, a number's format, the options of a select, a multi-select or
  a status (each a name, a color and, for a status, its group), or delete
  it. Each change is an action (`Notebook.Actions`: `AddField`,
  `UpdateField`, `DeleteField`), the same as an agent's.

  The LiveView opens it (`open/1`): `:list` for the list, `:new` for a new
  field's form. Cardbox's events tell everyone watching of each change.
  """
  use NotebookWeb, :live_component

  alias Cardbox.{Choice, Field}
  alias Notebook.Databases

  @choice_types ~w(select multi_select status)

  @doc "Opens the panel: its list of fields (`:list`) or a new field's form (`:new`)."
  def open(mode) when mode in [:list, :new],
    do: send_update(__MODULE__, id: "database-fields", open: mode)

  @impl true
  def update(%{open: :new}, socket), do: {:ok, new_field(socket)}
  def update(%{open: :list}, socket), do: {:ok, assign(socket, mode: :list, error: nil)}

  def update(assigns, socket) do
    {:ok,
     socket
     |> assign(assigns)
     |> assign_new(:mode, fn -> nil end)
     |> assign_new(:form, fn -> nil end)
     |> assign_new(:choices, fn -> [] end)
     |> assign_new(:error, fn -> nil end)
     |> assign_new(:targets, fn -> Databases.relation_targets(assigns.scope) end)
     |> keep_editing()}
  end

  # A field edited that someone deleted meanwhile: back to the list.
  defp keep_editing(%{assigns: %{mode: {:edit, key}, collection: collection}} = socket) do
    if Cardbox.Collection.field(collection, key),
      do: socket,
      else: assign(socket, mode: :list, form: nil)
  end

  defp keep_editing(socket), do: socket

  defp new_field(socket) do
    assign(socket,
      mode: :new,
      error: nil,
      form: to_form(%{"name" => "", "type" => "text"}, as: :field),
      choices: []
    )
  end

  @impl true
  def handle_event("close", _params, socket),
    do: {:noreply, assign(socket, mode: nil, form: nil, error: nil)}

  def handle_event("list", _params, socket),
    do: {:noreply, assign(socket, mode: :list, form: nil, error: nil)}

  def handle_event("new", _params, socket), do: {:noreply, new_field(socket)}

  def handle_event("edit", %{"key" => key}, socket) do
    case Cardbox.Collection.field(socket.assigns.collection, key) do
      nil ->
        {:noreply, socket}

      field ->
        params =
          %{"name" => field.name, "type" => field.type}
          |> Map.merge(Map.take(field.options, ~w(format currency)))
          |> Map.put("multiple", to_string(field.options["multiple"] == true))

        {:noreply,
         assign(socket,
           mode: {:edit, field.key},
           error: nil,
           form: to_form(params, as: :field),
           choices: Enum.map(Field.choices(field), &Map.take(&1, ~w(id name color group)))
         )}
    end
  end

  def handle_event("change", %{"field" => params}, socket) do
    choices = given_choices(params, socket.assigns.choices)
    type = params["type"]

    # A status starts with its three groups' choices, to rename.
    choices =
      if type == "status" and choices == [] and socket.assigns.mode == :new,
        do: Enum.map(Choice.default_status(), &Map.take(&1, ~w(name color group))),
        else: choices

    {:noreply, assign(socket, form: to_form(params, as: :field), choices: choices)}
  end

  def handle_event("add_choice", _params, socket) do
    %{choices: choices, form: form} = socket.assigns
    colors = Choice.colors()
    choice = %{"name" => "", "color" => Enum.at(colors, rem(length(choices), length(colors)))}
    choice = if form[:type].value == "status", do: Map.put(choice, "group", "todo"), else: choice
    {:noreply, assign(socket, choices: choices ++ [choice])}
  end

  def handle_event("remove_choice", %{"index" => index}, socket) do
    {:noreply,
     assign(socket, choices: List.delete_at(socket.assigns.choices, String.to_integer(index)))}
  end

  def handle_event("save", %{"field" => params}, socket) do
    choices = given_choices(params, socket.assigns.choices)
    socket = assign(socket, form: to_form(params, as: :field), choices: choices)
    params = Map.put(params, "choices", choices)
    page_id = socket.assigns.page.id

    {action, args} =
      case socket.assigns.mode do
        {:edit, key} ->
          {Notebook.Actions.UpdateField,
           params
           |> args(~w(name type format currency multiple related_page_id two_way))
           |> Map.merge(%{"page_id" => page_id, "field" => key})
           |> put_choices(params)}

        _new ->
          {Notebook.Actions.AddField,
           params
           |> args(~w(format currency date done multiple related_page_id two_way))
           |> Map.merge(%{"page_id" => page_id, "name" => params["name"] || ""})
           |> Map.put("type", params["type"])
           |> put_choices(params)}
      end

    case NotebookWeb.Act.act(socket.assigns.scope, action, args) do
      {:ok, _receipt} ->
        send(self(), :database_changed)
        {:noreply, assign(socket, mode: :list, form: nil, error: nil)}

      {:error, reason} ->
        {:noreply, assign(socket, error: Issho.Action.message(reason))}
    end
  end

  def handle_event("delete", %{"key" => key}, socket) do
    args = %{page_id: socket.assigns.page.id, field: key}

    case NotebookWeb.Act.act(socket.assigns.scope, Notebook.Actions.DeleteField, args) do
      {:ok, _receipt} ->
        send(self(), :database_changed)
        {:noreply, assign(socket, mode: :list, form: nil, error: nil)}

      {:error, reason} ->
        {:noreply, assign(socket, error: Issho.Action.message(reason))}
    end
  end

  # The form's values the action takes: a box ticked or not a boolean; a
  # person's and a relation's only for their type.
  defp args(params, keys) do
    keys = keys -- not_of_type(params["type"])

    params
    |> Map.take(keys)
    |> Map.reject(fn {_key, value} -> value in [nil, ""] end)
    |> Map.new(fn
      {key, value} when value in ["true", "false"] -> {key, value == "true"}
      {"related_page_id", id} -> {"related_page_id", String.to_integer(id)}
      pair -> pair
    end)
  end

  # The values a field of the type does not take.
  defp not_of_type("person"), do: ~w(related_page_id two_way)
  defp not_of_type("relation"), do: ~w(multiple)
  defp not_of_type(_type), do: ~w(multiple related_page_id two_way)

  # The options of a select, a multi-select or a status, without the blank ones.
  defp put_choices(args, %{"type" => type, "choices" => choices}) when type in @choice_types do
    choices =
      for choice <- choices, String.trim(choice["name"] || "") != "" do
        choice
        |> Map.take(~w(id name color group))
        |> Map.reject(fn {_key, value} -> value in [nil, ""] end)
        |> then(&if(type == "status", do: &1, else: Map.delete(&1, "group")))
      end

    Map.put(args, "choices", choices)
  end

  defp put_choices(args, _params), do: args

  # The choices of the form, in their order, each keeping its id.
  defp given_choices(%{"choices" => %{} = given}, choices) do
    given
    |> Enum.sort_by(fn {index, _choice} -> String.to_integer(index) end)
    |> Enum.map(fn {index, choice} ->
      had = Enum.at(choices, String.to_integer(index)) || %{}
      Map.merge(had, Map.take(choice, ~w(name color group)))
    end)
  end

  defp given_choices(_params, choices), do: choices

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id} class="database-fields">
      <div :if={@mode == :list} class="database-panel" id="fields-list">
        <div class="database-panel-head">
          <p class="eyebrow">Fields</p>
          <button type="button" class="copy-action" phx-click="close" phx-target={@myself}>
            Close
          </button>
        </div>
        <ul class="database-field-list">
          <li :for={field <- @collection.fields} id={"field-#{field.key}"}>
            <.icon name={type_icon(field.type)} class="size-4" />
            <span class="database-field-name">{field.name}</span>
            <span class="database-field-type">{type_name(field.type)}</span>
            <span :if={field.type == "relation"} class="database-field-choices">
              → {related_title(@targets, field)}
            </span>
            <span :if={field.type in ~w(select multi_select status)} class="database-field-choices">
              <span
                :for={choice <- Enum.take(Field.choices(field), 6)}
                class="cardbox-choice"
                data-color={choice["color"]}
              >
                {choice["name"]}
              </span>
            </span>
            <button
              type="button"
              class="database-add"
              phx-click="edit"
              phx-value-key={field.key}
              phx-target={@myself}
              aria-label={"Edit #{field.name}"}
            >
              <.icon name="hero-pencil-square" class="size-4" /> Edit
            </button>
          </li>
        </ul>
        <button type="button" class="database-add" phx-click="new" phx-target={@myself}>
          <.icon name="hero-plus" class="size-4" /> New field
        </button>
      </div>

      <.form
        :if={@form}
        for={@form}
        id="field-form"
        phx-change="change"
        phx-submit="save"
        phx-target={@myself}
        class="database-panel database-field-form"
      >
        <div class="database-panel-head">
          <p class="eyebrow">{if @mode == :new, do: "A new field", else: "The field"}</p>
        </div>
        <div class="folder-form">
          <input
            data-1p-ignore
            name="field[name]"
            value={@form[:name].value}
            placeholder="A field's name: Author, Category, Rating…"
            aria-label="Name"
            maxlength="60"
            required
            autofocus
          />
          <Erabi.Components.select
            id="field-type"
            name="field[type]"
            value={@form[:type].value}
            options={for {type, name} <- Databases.field_types(), do: {name, type}}
            label="Type"
            clearable={false}
          />
          <Erabi.Components.select
            :if={@form[:type].value == "number"}
            id="field-format"
            name="field[format]"
            value={@form[:format].value}
            options={for {format, name} <- Databases.number_formats(), do: {name, format}}
            label="Format"
            clearable={false}
          />
          <input
            :if={@form[:type].value == "number" and @form[:format].value == "currency"}
            data-1p-ignore
            name="field[currency]"
            value={@form[:currency].value || "EUR"}
            aria-label="Currency"
            placeholder="EUR"
            maxlength="3"
            size="4"
          />
          <label :if={@form[:type].value == "person"} class="database-check">
            <input type="hidden" name="field[multiple]" value="false" />
            <input
              type="checkbox"
              name="field[multiple]"
              value="true"
              checked={@form[:multiple].value in [true, "true"]}
            /> Several people
          </label>
          <%= if @form[:type].value == "relation" and not relation?(@mode, @collection) do %>
            <Erabi.Components.select
              id="field-related"
              name="field[related_page_id]"
              value={@form[:related_page_id].value}
              options={for {id, title, _collection} <- @targets, do: {title, to_string(id)}}
              label="The database it links to"
              placeholder="Links to…"
            />
            <label class="database-check">
              <input type="hidden" name="field[two_way]" value="false" />
              <input
                type="checkbox"
                name="field[two_way]"
                value="true"
                checked={@form[:two_way].value in [true, "true"]}
              /> Show the links on that database too
            </label>
          <% end %>
          <p :if={relation?(@mode, @collection)} class="field-hint">
            Links to {related_title(@targets, Cardbox.Collection.field(@collection, elem(@mode, 1)))}.
          </p>
          <%= if @form[:type].value == "repeat" and @mode == :new do %>
            <Erabi.Components.select
              id="field-date"
              name="field[date]"
              value={@form[:date].value}
              options={
                for {key, name} <- Databases.fields_of(@collection, ["date"]),
                    do: {"Moves #{name}", key}
              }
              label="The date it moves"
              clearable={false}
            />
            <Erabi.Components.select
              id="field-done"
              name="field[done]"
              value={@form[:done].value}
              options={
                for {key, name} <- Databases.fields_of(@collection, ~w(status checkbox)),
                    do: {"When #{name} is done", key}
              }
              label="When it is done"
              clearable={false}
            />
          <% end %>
        </div>

        <fieldset :if={@form[:type].value in ~w(select multi_select status)} class="database-choices">
          <legend>Options</legend>
          <p :if={@choices == []} class="field-hint">
            No options yet: add the ones a record picks from.
          </p>
          <div
            :for={{choice, i} <- Enum.with_index(@choices)}
            class="database-choice"
            id={"choice-#{i}"}
          >
            <span class="cardbox-choice database-choice-swatch" data-color={choice["color"]}></span>
            <input
              data-1p-ignore
              name={"field[choices][#{i}][name]"}
              value={choice["name"]}
              placeholder="An option: Fiction, Non-fiction…"
              aria-label={"Option #{i + 1}"}
              maxlength="100"
            />
            <select name={"field[choices][#{i}][color]"} aria-label={"Option #{i + 1}'s color"}>
              <option
                :for={color <- Choice.colors()}
                value={color}
                selected={choice["color"] == color}
              >
                {String.capitalize(color)}
              </option>
            </select>
            <select
              :if={@form[:type].value == "status"}
              name={"field[choices][#{i}][group]"}
              aria-label={"Option #{i + 1}'s group"}
            >
              <option
                :for={{group, label} <- [{"todo", "To do"}, {"doing", "Doing"}, {"done", "Done"}]}
                value={group}
                selected={(choice["group"] || "todo") == group}
              >
                {label}
              </option>
            </select>
            <button
              type="button"
              class="copy-action"
              phx-click="remove_choice"
              phx-value-index={i}
              phx-target={@myself}
              aria-label={"Remove option #{i + 1}"}
            >
              <.icon name="hero-x-mark" class="size-4" />
            </button>
          </div>
          <button type="button" class="database-add" phx-click="add_choice" phx-target={@myself}>
            <.icon name="hero-plus" class="size-4" /> Add an option
          </button>
          <p :if={match?({:edit, _}, @mode)} class="field-hint">
            An option removed is removed from the records that had it.
          </p>
        </fieldset>

        <p :if={@error} class="field-error" role="alert">{@error}</p>

        <div class="database-panel-actions">
          <button class="button button-primary" type="submit">
            {if @mode == :new, do: "Add field", else: "Save"}
          </button>
          <button
            :if={@mode == :new}
            class="copy-action"
            type="button"
            phx-click="close"
            phx-target={@myself}
          >
            Cancel
          </button>
          <button
            :if={@mode != :new}
            class="copy-action"
            type="button"
            phx-click="list"
            phx-target={@myself}
          >
            Back to the fields
          </button>
          <button
            :if={match?({:edit, _}, @mode)}
            type="button"
            class="copy-action database-danger"
            phx-click="delete"
            phx-value-key={elem(@mode, 1)}
            phx-target={@myself}
            data-confirm={"Delete the field #{@form[:name].value}, and its values in every record?"}
          >
            <.icon name="hero-trash" class="size-4" /> Delete field
          </button>
        </div>
      </.form>
    </div>
    """
  end

  @icons %{
    "text" => "hero-bars-3-bottom-left",
    "number" => "hero-hashtag",
    "checkbox" => "hero-check-circle",
    "date" => "hero-calendar",
    "select" => "hero-chevron-down",
    "multi_select" => "hero-list-bullet",
    "status" => "hero-signal",
    "person" => "hero-user",
    "relation" => "hero-arrows-right-left",
    "url" => "hero-link",
    "email" => "hero-at-symbol",
    "file" => "hero-paper-clip",
    "repeat" => "hero-arrow-path"
  }

  # Whether the field edited is a relation already: it keeps what it links to.
  defp relation?({:edit, key}, collection),
    do: match?(%Field{type: "relation"}, Cardbox.Collection.field(collection, key))

  defp relation?(_mode, _collection), do: false

  # The title of the database a relation links to, if the person reads it.
  defp related_title(targets, %Field{options: %{"collection_id" => id}}) do
    Enum.find_value(targets, "a database you cannot open", fn {_page, title, collection} ->
      if collection == id, do: title
    end)
  end

  defp related_title(_targets, _field), do: "a database"

  @doc "The icon of a type of field."
  def type_icon(type), do: Map.get(@icons, type, "hero-square-3-stack-3d")

  @doc "The name of a type of field, as people read it."
  def type_name(type) do
    case List.keyfind(Databases.field_types(), type, 0) do
      {_type, name} -> name
      nil -> type |> String.replace("_", " ") |> String.capitalize()
    end
  end
end
