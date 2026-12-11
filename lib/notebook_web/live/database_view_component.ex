defmodule NotebookWeb.DatabaseViewComponent do
  @moduledoc """
  A database view's own bar: the filter and the sorts it keeps, as chips
  everyone who opens it sees, and for its editors a condition or a sort to
  add, and its settings: its name, what its type shows (a board's field
  to group by and the fields on its cards, a calendar's date, a table's
  columns, a chart's kind and fields), and Delete.

  What the table's own filters do (Masu's, "Add filter") is the person's,
  for now; what this bar keeps is the view's (`Cardbox.View`'s query), for
  everyone. Each change is an action (`UpdateView`, `DeleteView`), the
  same as an agent's.
  """
  use NotebookWeb, :live_component

  alias Cardbox.{Field, Type}

  @impl true
  def update(assigns, socket) do
    {:ok,
     socket
     |> assign(assigns)
     |> assign_new(:adding, fn -> nil end)
     |> assign_new(:draft, fn -> %{} end)
     |> assign_new(:settings?, fn -> false end)
     |> assign_new(:error, fn -> nil end)
     |> reset_on_new_view()}
  end

  # Another view: its own bar, closed.
  defp reset_on_new_view(%{assigns: %{view: view}} = socket) do
    if socket.assigns[:shown] == view.id,
      do: socket,
      else: assign(socket, shown: view.id, adding: nil, draft: %{}, settings?: false, error: nil)
  end

  @impl true
  def handle_event("add_filter", _params, socket),
    do:
      {:noreply, assign(socket, adding: :filter, draft: first_draft(socket, :filter), error: nil)}

  def handle_event("add_sort", _params, socket),
    do: {:noreply, assign(socket, adding: :sort, draft: first_draft(socket, :sort), error: nil)}

  def handle_event("cancel", _params, socket),
    do: {:noreply, assign(socket, adding: nil, draft: %{}, error: nil)}

  def handle_event("draft", %{"draft" => draft}, socket) do
    field = field(socket.assigns.collection, draft["field"])
    previous = socket.assigns.draft

    # Another field or operator: its own operators and values.
    draft =
      cond do
        field == nil -> draft
        draft["field"] != previous["field"] -> first_condition(field)
        draft["op"] != previous["op"] -> Map.delete(draft, "value")
        true -> draft
      end

    {:noreply, assign(socket, draft: draft)}
  end

  def handle_event("save_filter", %{"draft" => draft}, socket) do
    case condition(socket.assigns.collection, draft) do
      {:ok, condition} ->
        save_query(
          socket,
          conditions(socket.assigns.view) ++ [condition],
          sorts(socket.assigns.view)
        )

      {:error, message} ->
        {:noreply, assign(socket, error: message)}
    end
  end

  def handle_event("save_sort", %{"draft" => %{"field" => key, "dir" => dir}}, socket) do
    sorts = Enum.reject(sorts(socket.assigns.view), &(&1["field"] == key))

    save_query(
      socket,
      conditions(socket.assigns.view),
      sorts ++ [%{"field" => key, "dir" => dir}]
    )
  end

  def handle_event("remove_filter", %{"index" => index}, socket) do
    conditions = List.delete_at(conditions(socket.assigns.view), String.to_integer(index))
    save_query(socket, conditions, sorts(socket.assigns.view))
  end

  def handle_event("remove_sort", %{"index" => index}, socket) do
    sorts = List.delete_at(sorts(socket.assigns.view), String.to_integer(index))
    save_query(socket, conditions(socket.assigns.view), sorts)
  end

  def handle_event("clear_filter", _params, socket),
    do: save_query(socket, [], sorts(socket.assigns.view))

  def handle_event("settings", _params, socket),
    do:
      {:noreply, assign(socket, settings?: not socket.assigns.settings?, adding: nil, error: nil)}

  def handle_event("save_settings", %{"view" => params}, socket) do
    args = %{
      page_id: socket.assigns.page.id,
      view_id: socket.assigns.view.id,
      name: String.trim(params["name"] || ""),
      options: options(socket.assigns.view, socket.assigns.collection, params)
    }

    args = if args.name == "", do: Map.delete(args, :name), else: args

    case NotebookWeb.Act.act(socket.assigns.scope, Notebook.Actions.UpdateView, args) do
      {:ok, _receipt} ->
        send(self(), :database_changed)
        {:noreply, assign(socket, settings?: false, error: nil)}

      {:error, reason} ->
        {:noreply, assign(socket, error: Issho.Action.message(reason))}
    end
  end

  def handle_event("delete_view", _params, socket) do
    args = %{page_id: socket.assigns.page.id, view_id: socket.assigns.view.id}

    case NotebookWeb.Act.act(socket.assigns.scope, Notebook.Actions.DeleteView, args) do
      {:ok, _receipt} ->
        send(self(), :database_changed)
        {:noreply, assign(socket, settings?: false, error: nil)}

      {:error, reason} ->
        {:noreply, assign(socket, error: Issho.Action.message(reason))}
    end
  end

  defp save_query(socket, conditions, sorts) do
    query =
      (socket.assigns.view.query || %{})
      |> Map.drop(["filter", "sort"])
      |> then(&if(conditions == [], do: &1, else: Map.put(&1, "filter", %{"and" => conditions})))
      |> then(&if(sorts == [], do: &1, else: Map.put(&1, "sort", sorts)))

    args = %{page_id: socket.assigns.page.id, view_id: socket.assigns.view.id, query: query}

    case NotebookWeb.Act.act(socket.assigns.scope, Notebook.Actions.UpdateView, args) do
      {:ok, _receipt} ->
        send(self(), :database_changed)
        {:noreply, assign(socket, adding: nil, draft: %{}, error: nil)}

      {:error, reason} ->
        {:noreply, assign(socket, error: Issho.Action.message(reason))}
    end
  end

  ## The view's query, as chips

  # The conditions of a view's filter that are one "and" of conditions on
  # fields (what this bar makes); :custom for any other (an agent's "or").
  defp conditions(%{query: query}) do
    case query["filter"] do
      nil ->
        []

      %{"field" => _} = condition ->
        [condition]

      %{"and" => list} when is_list(list) ->
        if Enum.all?(list, &Map.has_key?(&1, "field")), do: list, else: :custom

      _other ->
        :custom
    end
  end

  defp sorts(%{query: query}), do: query["sort"] || []

  defp first_draft(socket, :filter) do
    case filterable(socket.assigns.collection) do
      [field | _] -> first_condition(field)
      [] -> %{}
    end
  end

  defp first_draft(socket, :sort) do
    case sortable(socket.assigns.collection) do
      [field | _] -> %{"field" => field.key, "dir" => "asc"}
      [] -> %{}
    end
  end

  defp first_condition(field) do
    op = field |> ops() |> List.first()
    %{"field" => field.key, "op" => op}
  end

  # The operators the bar offers for a field: Cardbox's, but those of two
  # values (between).
  defp ops(field),
    do: field |> Type.operators() |> Enum.map(&to_string/1) |> Kernel.--(["between"])

  defp filterable(collection),
    do: Enum.filter(collection.fields, &(ops(&1) != [] and not Type.system?(&1.type)))

  defp sortable(collection), do: Enum.filter(collection.fields, &Type.sortable?/1)

  defp field(collection, key), do: Cardbox.Collection.field(collection, key)

  # The condition of the draft, as the view keeps it.
  defp condition(collection, %{"field" => key, "op" => op} = draft) do
    field = field(collection, key)

    cond do
      field == nil ->
        {:error, "Choose a field."}

      op in ~w(is_empty is_not_empty) ->
        {:ok, %{"field" => key, "op" => op}}

      true ->
        case value(field, op, draft["value"]) do
          nil -> {:error, "Choose a value."}
          value -> {:ok, %{"field" => key, "op" => op, "value" => value}}
        end
    end
  end

  defp condition(_collection, _draft), do: {:error, "Choose a field."}

  defp value(_field, _op, value) when value in [nil, ""], do: nil
  defp value(%Field{type: "checkbox"}, _op, value), do: value == "true"
  defp value(_field, op, value) when op in ~w(in not_in has_any has_all has_none), do: [value]

  defp value(%Field{type: "number"}, _op, value) do
    case Float.parse(value) do
      {number, _rest} -> if number == trunc(number), do: trunc(number), else: number
      :error -> nil
    end
  end

  defp value(_field, _op, value), do: value

  @op_names %{
    "eq" => "is",
    "neq" => "is not",
    "contains" => "contains",
    "not_contains" => "does not contain",
    "starts_with" => "starts with",
    "ends_with" => "ends with",
    "is_empty" => "is empty",
    "is_not_empty" => "is not empty",
    "gt" => ">",
    "gte" => "≥",
    "lt" => "<",
    "lte" => "≤",
    "before" => "is before",
    "after" => "is after",
    "on_or_before" => "is on or before",
    "on_or_after" => "is on or after",
    "within" => "is within",
    "in" => "is any of",
    "not_in" => "is none of",
    "in_group" => "is in the group",
    "has_any" => "has any of",
    "has_all" => "has all of",
    "has_none" => "has none of"
  }

  @within ~w(past_week past_month past_year this_week this_month this_year next_week next_month next_year)
  @groups [{"todo", "To do"}, {"doing", "Doing"}, {"done", "Done"}]

  defp op_name(op), do: Map.get(@op_names, op, op)

  defp chip(collection, people, %{"field" => key, "op" => op} = condition) do
    case field(collection, key) do
      nil ->
        "#{key} #{op_name(op)}"

      field ->
        value =
          case Map.fetch(condition, "value") do
            {:ok, value} -> " " <> value_name(field, people, value)
            :error -> ""
          end

        "#{field.name} #{op_name(op)}#{value}"
    end
  end

  defp value_name(field, people, values) when is_list(values),
    do: Enum.map_join(values, ", ", &value_name(field, people, &1))

  defp value_name(%Field{type: "checkbox"}, _people, value),
    do: if(value in [true, "true"], do: "checked", else: "unchecked")

  defp value_name(%Field{type: "person"}, _people, "me"), do: "me"

  defp value_name(%Field{type: "person"}, people, id),
    do: Enum.find_value(people, id, &(to_string(&1.id) == to_string(id) && &1.name))

  defp value_name(%Field{type: "status"} = field, _people, group)
       when group in ~w(todo doing done) do
    if Enum.any?(Field.choices(field), &(&1["id"] == group)),
      do: choice_name(field, group),
      else: @groups |> List.keyfind(group, 0) |> elem(1)
  end

  defp value_name(%Field{type: type} = field, _people, value)
       when type in ~w(select multi_select status),
       do: choice_name(field, value)

  defp value_name(_field, _people, value) when is_binary(value),
    do: String.replace(value, "_", " ")

  defp value_name(_field, _people, value), do: to_string(value)

  defp choice_name(field, value),
    do:
      Enum.find_value(
        Field.choices(field),
        to_string(value),
        &((&1["id"] == value || &1["name"] == value) && &1["name"])
      )

  defp sort_name(collection, %{"field" => key} = sort) do
    name = (field(collection, key) || %{name: key}).name
    if sort["dir"] == "desc", do: "#{name} ↓", else: "#{name} ↑"
  end

  ## A view's settings, by its type

  defp options(%{type: "board"} = view, _collection, params) do
    %{
      "group_by" => params["group_by"] || view.options["group_by"],
      "card_fields" => checked(params["card_fields"])
    }
  end

  defp options(%{type: "calendar"} = view, _collection, params),
    do: %{"date_field" => params["date_field"] || view.options["date_field"]}

  defp options(%{type: "table"}, collection, params) do
    shown = checked(params["shown"])
    %{"hidden" => for(field <- collection.fields, field.key not in shown, do: field.key)}
  end

  defp options(%{type: "chart"}, _collection, params) do
    %{"kind" => params["kind"], "x" => params["x"], "color" => blank(params["color"])}
    |> Map.reject(fn {key, value} -> key != "color" and value in [nil, ""] end)
  end

  defp options(%{type: "gallery"}, _collection, params) do
    %{
      "cover" => blank(params["cover"]),
      "card_fields" => checked(params["card_fields"]),
      "size" => params["size"] || "medium",
      "fit" => params["fit"] || "cover",
      "shape" => params["shape"] || "wide"
    }
  end

  defp options(_view, _collection, _params), do: %{}

  # A form's checkboxes: the keys checked, in the fields' order.
  defp checked(%{} = boxes), do: for({key, "true"} <- boxes, do: key)
  defp checked(_boxes), do: []

  defp blank(""), do: nil
  defp blank(value), do: value

  defp fields_of(collection, types), do: Enum.filter(collection.fields, &(&1.type in types))

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        conditions: conditions(assigns.view),
        sorts: sorts(assigns.view)
      )

    ~H"""
    <div id={@id} class="database-view-bar">
      <div class="database-chips">
        <%= if @conditions == :custom do %>
          <span class="database-chip">
            <.icon name="hero-funnel" class="size-4" /> A filter of its own
            <button
              :if={@can_edit?}
              type="button"
              phx-click="clear_filter"
              phx-target={@myself}
              aria-label="Clear the filter"
            >
              <.icon name="hero-x-mark" class="size-3" />
            </button>
          </span>
        <% else %>
          <span
            :for={{condition, i} <- Enum.with_index(@conditions)}
            class="database-chip"
            id={"filter-#{i}"}
          >
            <.icon name="hero-funnel" class="size-4" />{chip(@collection, @people, condition)}
            <button
              :if={@can_edit?}
              type="button"
              phx-click="remove_filter"
              phx-value-index={i}
              phx-target={@myself}
              aria-label={"Remove the filter #{chip(@collection, @people, condition)}"}
            >
              <.icon name="hero-x-mark" class="size-3" />
            </button>
          </span>
        <% end %>
        <span :for={{sort, i} <- Enum.with_index(@sorts)} class="database-chip" id={"sort-#{i}"}>
          <.icon name="hero-arrows-up-down" class="size-4" />{sort_name(@collection, sort)}
          <button
            :if={@can_edit?}
            type="button"
            phx-click="remove_sort"
            phx-value-index={i}
            phx-target={@myself}
            aria-label={"Remove the sort #{sort_name(@collection, sort)}"}
          >
            <.icon name="hero-x-mark" class="size-3" />
          </button>
        </span>
        <%= if @can_edit? do %>
          <button
            type="button"
            class="database-chip-add"
            id="view-add-filter"
            phx-click="add_filter"
            phx-target={@myself}
          >
            <.icon name="hero-plus" class="size-3" /> Filter
          </button>
          <button
            type="button"
            class="database-chip-add"
            id="view-add-sort"
            phx-click="add_sort"
            phx-target={@myself}
          >
            <.icon name="hero-plus" class="size-3" /> Sort
          </button>
          <button
            type="button"
            class={["database-chip-add database-view-settings", @settings? && "is-open"]}
            id="view-settings"
            phx-click="settings"
            phx-target={@myself}
          >
            <.icon name="hero-cog-6-tooth" class="size-4" /> {@view.name} settings
          </button>
        <% end %>
      </div>

      <.form
        :if={@adding == :filter}
        for={%{}}
        as={:draft}
        id="view-filter-form"
        phx-change="draft"
        phx-submit="save_filter"
        phx-target={@myself}
        class="database-panel database-inline-form"
      >
        <.draft_filter collection={@collection} people={@people} draft={@draft} />
        <button class="button button-primary" type="submit">Add filter</button>
        <button class="copy-action" type="button" phx-click="cancel" phx-target={@myself}>Cancel</button>
        <p class="field-hint database-inline-hint">
          Everyone who opens {@view.name} sees it filtered.
        </p>
        <p :if={@error} class="field-error" role="alert">{@error}</p>
      </.form>

      <.form
        :if={@adding == :sort}
        for={%{}}
        as={:draft}
        id="view-sort-form"
        phx-change="draft"
        phx-submit="save_sort"
        phx-target={@myself}
        class="database-panel database-inline-form"
      >
        <select name="draft[field]" aria-label="Sort by">
          <option
            :for={field <- sortable(@collection)}
            value={field.key}
            selected={@draft["field"] == field.key}
          >
            {field.name}
          </option>
        </select>
        <select name="draft[dir]" aria-label="Direction">
          <option value="asc" selected={@draft["dir"] != "desc"}>Ascending</option>
          <option value="desc" selected={@draft["dir"] == "desc"}>Descending</option>
        </select>
        <button class="button button-primary" type="submit">Add sort</button>
        <button class="copy-action" type="button" phx-click="cancel" phx-target={@myself}>Cancel</button>
        <p :if={@error} class="field-error" role="alert">{@error}</p>
      </.form>

      <.form
        :if={@settings?}
        for={%{}}
        as={:view}
        id="view-settings-form"
        phx-submit="save_settings"
        phx-target={@myself}
        class="database-panel database-view-form"
      >
        <div class="database-panel-head">
          <p class="eyebrow">The view</p>
        </div>
        <label class="database-setting">
          <span>Name</span>
          <input data-1p-ignore name="view[name]" value={@view.name} maxlength="60" required />
        </label>
        <.type_settings view={@view} collection={@collection} />
        <p :if={@error} class="field-error" role="alert">{@error}</p>
        <div class="database-panel-actions">
          <button class="button button-primary" type="submit">Save</button>
          <button class="copy-action" type="button" phx-click="settings" phx-target={@myself}>Cancel</button>
          <button
            :if={@views_count > 1}
            type="button"
            class="copy-action database-danger"
            phx-click="delete_view"
            phx-target={@myself}
            data-confirm={"Delete the view #{@view.name}? Its records stay, in the other views."}
          >
            <.icon name="hero-trash" class="size-4" /> Delete view
          </button>
        </div>
      </.form>
    </div>
    """
  end

  attr :collection, :any, required: true
  attr :people, :list, required: true
  attr :draft, :map, required: true

  defp draft_filter(assigns) do
    field = field(assigns.collection, assigns.draft["field"])
    assigns = assign(assigns, field: field, ops: (field && ops(field)) || [])

    ~H"""
    <select name="draft[field]" aria-label="Field">
      <option :for={f <- filterable(@collection)} value={f.key} selected={@draft["field"] == f.key}>
        {f.name}
      </option>
    </select>
    <select :if={@field} name="draft[op]" aria-label="Condition">
      <option :for={op <- @ops} value={op} selected={@draft["op"] == op}>{op_name(op)}</option>
    </select>
    <.draft_value
      :if={@field != nil and @draft["op"] not in ~w(is_empty is_not_empty)}
      field={@field}
      op={@draft["op"]}
      value={@draft["value"]}
      people={@people}
    />
    """
  end

  attr :field, :any, required: true
  attr :op, :string, required: true
  attr :value, :any, default: nil
  attr :people, :list, required: true

  defp draft_value(%{field: %Field{type: "checkbox"}} = assigns) do
    ~H"""
    <select name="draft[value]" aria-label="Value">
      <option value="true" selected={@value != "false"}>checked</option>
      <option value="false" selected={@value == "false"}>unchecked</option>
    </select>
    """
  end

  defp draft_value(%{op: "in_group"} = assigns) do
    assigns = assign(assigns, groups: @groups)

    ~H"""
    <select name="draft[value]" aria-label="Group">
      <option :for={{group, name} <- @groups} value={group} selected={@value == group}>{name}</option>
    </select>
    """
  end

  defp draft_value(%{op: "within"} = assigns) do
    assigns = assign(assigns, within: @within)

    ~H"""
    <select name="draft[value]" aria-label="When">
      <option :for={w <- @within} value={w} selected={@value == w}>
        {String.replace(w, "_", " ")}
      </option>
    </select>
    """
  end

  defp draft_value(%{field: %Field{type: type}} = assigns)
       when type in ~w(select multi_select status) do
    ~H"""
    <select name="draft[value]" aria-label="Value">
      <option value="">Choose…</option>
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

  defp draft_value(%{field: %Field{type: "person"}} = assigns) do
    ~H"""
    <select name="draft[value]" aria-label="Person">
      <option value="me" selected={@value in [nil, "me"]}>Me (whoever opens it)</option>
      <option :for={person <- @people} value={person.id} selected={@value == to_string(person.id)}>
        {person.name}
      </option>
    </select>
    """
  end

  defp draft_value(%{field: %Field{type: "date"}} = assigns) do
    ~H"""
    <input type="date" name="draft[value]" value={@value} aria-label="Day" />
    """
  end

  defp draft_value(%{field: %Field{type: "number"}} = assigns) do
    ~H"""
    <input type="number" step="any" name="draft[value]" value={@value} aria-label="Value" />
    """
  end

  defp draft_value(assigns) do
    ~H"""
    <input
      data-1p-ignore
      name="draft[value]"
      value={@value}
      aria-label="Value"
      placeholder="A value…"
    />
    """
  end

  attr :view, :any, required: true
  attr :collection, :any, required: true

  defp type_settings(%{view: %{type: "board"}} = assigns) do
    assigns =
      assign(assigns,
        groupable: fields_of(assigns.collection, ~w(status select person checkbox)),
        cards: assigns.view.options["card_fields"] || []
      )

    ~H"""
    <label class="database-setting">
      <span>Columns by</span>
      <select name="view[group_by]">
        <option :for={f <- @groupable} value={f.key} selected={@view.options["group_by"] == f.key}>
          {f.name}
        </option>
      </select>
    </label>
    <p class="field-hint">
      A board has a column for each option of a status, a select, a person or a checkbox field: moving a card between columns changes that field.
    </p>
    <fieldset class="database-setting database-checks">
      <legend>On its cards</legend>
      <label :for={f <- @collection.fields}>
        <input type="hidden" name={"view[card_fields][#{f.key}]"} value="false" />
        <input
          type="checkbox"
          name={"view[card_fields][#{f.key}]"}
          value="true"
          checked={f.key in @cards}
        />
        {f.name}
      </label>
    </fieldset>
    """
  end

  defp type_settings(%{view: %{type: "gallery"}} = assigns) do
    assigns =
      assign(assigns,
        covers: fields_of(assigns.collection, ~w(file url)),
        cards: assigns.view.options["card_fields"] || []
      )

    ~H"""
    <label class="database-setting">
      <span>Its cover</span>
      <select name="view[cover]">
        <option value="">No cover</option>
        <option :for={f <- @covers} value={f.key} selected={@view.options["cover"] == f.key}>
          {f.name}
        </option>
      </select>
    </label>
    <label class="database-setting">
      <span>Its cards</span>
      <select name="view[size]">
        <option
          :for={{size, label} <- [{"small", "Small"}, {"medium", "Medium"}, {"large", "Large"}]}
          value={size}
          selected={(@view.options["size"] || "medium") == size}
        >
          {label}
        </option>
      </select>
    </label>
    <label class="database-setting">
      <span>Its images</span>
      <select name="view[fit]">
        <option value="cover" selected={@view.options["fit"] != "contain"}>Fill the card</option>
        <option value="contain" selected={@view.options["fit"] == "contain"}>Show whole</option>
      </select>
    </label>
    <label class="database-setting">
      <span>Cover shape</span>
      <select name="view[shape]">
        <option
          :for={
            {shape, label} <- [{"wide", "Wide"}, {"square", "Square"}, {"tall", "Tall, as a book"}]
          }
          value={shape}
          selected={(@view.options["shape"] || "wide") == shape}
        >
          {label}
        </option>
      </select>
    </label>
    <p :if={@covers == []} class="field-hint">
      A card's cover is the first image of a Files field, or the image a Link field links to: add one.
    </p>
    <fieldset class="database-setting database-checks">
      <legend>On its cards</legend>
      <label :for={f <- @collection.fields}>
        <input type="hidden" name={"view[card_fields][#{f.key}]"} value="false" />
        <input
          type="checkbox"
          name={"view[card_fields][#{f.key}]"}
          value="true"
          checked={f.key in @cards}
        />
        {f.name}
      </label>
    </fieldset>
    """
  end

  defp type_settings(%{view: %{type: "calendar"}} = assigns) do
    assigns = assign(assigns, dates: fields_of(assigns.collection, ["date"]))

    ~H"""
    <label class="database-setting">
      <span>Its days</span>
      <select name="view[date_field]">
        <option :for={f <- @dates} value={f.key} selected={@view.options["date_field"] == f.key}>
          {f.name}
        </option>
      </select>
    </label>
    """
  end

  defp type_settings(%{view: %{type: "table"}} = assigns) do
    assigns = assign(assigns, hidden: assigns.view.options["hidden"] || [])

    ~H"""
    <fieldset class="database-setting database-checks">
      <legend>Its columns</legend>
      <label :for={f <- @collection.fields}>
        <input type="hidden" name={"view[shown][#{f.key}]"} value="false" />
        <input
          type="checkbox"
          name={"view[shown][#{f.key}]"}
          value="true"
          checked={f.key not in @hidden}
        />
        {f.name}
      </label>
    </fieldset>
    """
  end

  defp type_settings(%{view: %{type: "chart"}} = assigns) do
    assigns =
      assign(assigns,
        kinds: Cardbox.Chart.kinds(),
        axes: Enum.reject(assigns.collection.fields, &(&1.type in ~w(file repeat)))
      )

    ~H"""
    <label class="database-setting">
      <span>Kind</span>
      <select name="view[kind]">
        <option :for={kind <- @kinds} value={kind} selected={(@view.options["kind"] || "bar") == kind}>
          {String.capitalize(kind)}
        </option>
      </select>
    </label>
    <label class="database-setting">
      <span>Records by</span>
      <select name="view[x]">
        <option
          :for={f <- @axes}
          value={f.key}
          selected={key_of(@collection, @view.options["x"]) == f.key}
        >
          {f.name}
        </option>
      </select>
    </label>
    <label class="database-setting">
      <span>Colored by</span>
      <select name="view[color]">
        <option value="">Nothing</option>
        <option
          :for={f <- @axes}
          value={f.key}
          selected={key_of(@collection, @view.options["color"]) == f.key}
        >
          {f.name}
        </option>
      </select>
    </label>
    """
  end

  defp type_settings(assigns), do: ~H""

  defp key_of(_collection, nil), do: nil

  defp key_of(collection, ref) when is_binary(ref) do
    case Cardbox.Collection.field(collection, ref) do
      nil -> ref
      field -> field.key
    end
  end

  defp key_of(_collection, _ref), do: nil
end
