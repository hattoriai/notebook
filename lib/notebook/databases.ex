defmodule Notebook.Databases do
  @moduledoc """
  Database pages: records of one kind with fields people define, seen as
  a table (Masu), a board (Narabe), a calendar (Koyomi) or a chart (Fude).
  A database page owns a Cardbox collection (`Notebook.Cardbox`); who may
  read and change it is who may read and edit the page.

  A new database starts with a Name, a Status, an Owner, a Due date and
  Tags, and a view of each type.
  """
  alias Notebook.Accounts.{Scope, User}
  alias Notebook.Cardbox, as: Box
  alias Notebook.{Pages, Spaces}
  alias Notebook.Pages.Page

  @default_fields [
    %{name: "Name", type: "text"},
    %{name: "Status", type: "status"},
    %{name: "Owner", type: "person"},
    %{name: "Due", type: "date"},
    %{name: "Tags", type: "multi_select", options: %{choices: []}}
  ]

  @view_types [
    {"table", "Table", "hero-table-cells"},
    {"board", "Board", "hero-view-columns"},
    {"calendar", "Calendar", "hero-calendar-days"},
    {"chart", "Chart", "hero-chart-bar"}
  ]

  @field_types [
    {"text", "Text"},
    {"number", "Number"},
    {"checkbox", "Checkbox"},
    {"date", "Date"},
    {"select", "Select"},
    {"multi_select", "Multi-select"},
    {"status", "Status"},
    {"person", "Person"},
    {"url", "Link"},
    {"email", "Email"},
    {"file", "Files"},
    {"repeat", "Repeats"}
  ]

  @number_formats [
    {"number", "Number"},
    {"integer", "Whole number"},
    {"percent", "Percent"},
    {"currency", "Money"}
  ]

  # The largest file a record takes, from a person or an agent.
  @max_file 25_000_000

  @doc "The types of views a database shows: `{type, name, icon}`."
  def view_types, do: @view_types

  @doc "The types of fields people add: `{type, name}`."
  def field_types, do: @field_types

  @doc "How a number field shows its numbers: `{format, name}`."
  def number_formats, do: @number_formats

  @doc "The largest file a record takes."
  def max_file, do: @max_file

  @doc """
  Makes a database page's collection, with the default fields (or
  `fields`) and a view of each type: the scope edits the page.
  """
  def create(%Scope{} = scope, %Page{kind: "database"} = page, fields \\ @default_fields) do
    with {:ok, collection} <-
           Box.create_collection(%{name: page.title, owner: {"page", page.id}, fields: fields},
             actor: scope
           ) do
      for {type, name, _icon} <- @view_types,
          options = default_options(type, collection),
          options != :none do
        {:ok, _} =
          Box.save_view(collection, %{name: name, type: type, options: options}, actor: scope)
      end

      {:ok, Box.get_collection!(collection.id)}
    end
  end

  # A view's options from the collection's fields: a board groups by its
  # first status (or select, person, checkbox) and shows a few fields on
  # its cards, a calendar shows its first
  # date, a chart counts by what a board groups by. :none when it cannot.
  defp default_options("table", _collection), do: %{}

  defp default_options("board", collection) do
    case field_of(collection, ~w(status select person checkbox)) do
      nil -> :none
      field -> %{group_by: field.key, card_fields: card_fields(collection, field)}
    end
  end

  defp default_options("calendar", collection) do
    case field_of(collection, ~w(date)) do
      nil -> :none
      field -> %{date_field: field.key}
    end
  end

  defp default_options("chart", collection) do
    case field_of(collection, ~w(status select person checkbox)) do
      nil -> :none
      field -> %{kind: "bar", x: field.key, y: "count"}
    end
  end

  # Under a card's title: up to three of its people, days and choices,
  # not the one the board groups by.
  defp card_fields(collection, group_by) do
    collection.fields
    |> Enum.filter(&(&1.type in ~w(person date select multi_select) and &1.key != group_by.key))
    |> Enum.take(3)
    |> Enum.map(& &1.key)
  end

  defp field_of(collection, types), do: Enum.find(collection.fields, &(&1.type in types))

  @doc "A database page's collection, or nil."
  def collection(%Page{kind: "database", id: id}),
    do: List.first(Box.list_collections({"page", id}))

  def collection(_page), do: nil

  @doc "The collection's views, in their order."
  def views(collection), do: Box.list_views(collection)

  @doc "The people a person field offers: the members of the page's space, by `user:<id>`."
  def people(%Page{space_id: space_id}) do
    space_id
    |> then(&%Notebook.Spaces.Space{id: &1})
    |> Spaces.members()
    |> Enum.map(&%{id: "user:#{&1.user.id}", name: &1.user.name})
  end

  @doc "Who \"me\" is in a query: the scope's person."
  def me(%Scope{user: %User{id: id}}), do: "user:#{id}"

  @doc "The records of a view, for the scope."
  def records(scope, collection, view) do
    {:ok, records} = Box.list(collection, view, me: me(scope))
    records
  end

  @doc "Adds a view of a type: the page's editors may."
  def add_view(scope, collection, type) do
    case List.keyfind(@view_types, type, 0) do
      {^type, name, _icon} ->
        case default_options(type, collection) do
          :none ->
            {:error, "A #{String.downcase(name)} needs a field it can use: add one first."}

          options ->
            Box.save_view(collection, %{name: name, type: type, options: options}, actor: scope)
        end

      nil ->
        {:error, "No such view."}
    end
  end

  @doc """
  Changes a view: the page's editors may. Its `name`, its `options` (those
  of its type, merged with those it has: a board's `group_by` and
  `card_fields`, a calendar's `date_field`, a table's `hidden` columns, a
  chart's `kind`, `x`, `y` and `color`), and its `query` (its filter and
  sorts, `Cardbox.Query`'s format), which every person who opens it sees.
  """
  def update_view(scope, collection, view_id, params) do
    params = stringify(params)

    case view_of(collection, view_id) do
      nil ->
        {:error, "No such view."}

      view ->
        attrs =
          %{}
          |> then(&if(present(params["name"]), do: Map.put(&1, :name, params["name"]), else: &1))
          |> then(fn attrs ->
            case params["options"] do
              %{} = options ->
                Map.put(attrs, :options, Map.merge(view.options, stringify(options)))

              _none ->
                attrs
            end
          end)
          |> then(fn attrs ->
            case params["query"] do
              %{} = query -> Map.put(attrs, :query, stringify(query))
              _none -> attrs
            end
          end)

        Box.update_view(collection, view, attrs, actor: scope)
    end
  end

  @doc "Deletes a view, but not a database's last: the page's editors may."
  def delete_view(scope, collection, view_id) do
    case {view_of(collection, view_id), views(collection)} do
      {nil, _views} -> {:error, "No such view."}
      {_view, [_last]} -> {:error, "A database keeps one view at least."}
      {view, _views} -> Box.delete_view(collection, view, actor: scope)
    end
  end

  defp view_of(collection, id),
    do: Enum.find(views(collection), &(to_string(&1.id) == to_string(id)))

  @doc """
  Adds a field: the page's editors may. A number takes its `format`, and
  a `currency` (`"EUR"`) as money; a repeat its `date` and `done` fields
  (by key), else the database's first date and its first status or
  checkbox.
  """
  def add_field(scope, collection, %{"name" => name, "type" => type} = params) do
    Box.add_field(
      collection,
      %{name: name, type: type, options: options(collection, type, params)},
      actor: scope
    )
  end

  defp options(_collection, type, params) when type in ~w(select multi_select),
    do: %{choices: choices(params["choices"]) || []}

  defp options(_collection, "status", params) do
    case choices(params["choices"]) do
      nil -> %{}
      choices -> %{choices: choices}
    end
  end

  defp options(_collection, "number", params) do
    case params["format"] do
      "currency" -> %{format: "currency", currency: currency(params["currency"])}
      format when format in ~w(number integer percent) -> %{format: format}
      _ -> %{}
    end
  end

  defp options(collection, "repeat", params) do
    %{
      date: present(params["date"]) || key_of(field_of(collection, ~w(date))),
      done: present(params["done"]) || key_of(field_of(collection, ~w(status checkbox)))
    }
  end

  defp options(_collection, _type, _params), do: %{}

  @doc """
  Changes a field: the page's editors may. Its `name`, its `type` (its
  values converted, `Cardbox.update_field/4`), a number's `format` and
  `currency`, and the `choices` of a select, a multi-select or a status
  (each a name, and maybe its id, color and group: a choice given by its
  id is renamed, one left out is removed from the records that had it).
  """
  def update_field(scope, collection, field_ref, params) do
    case Cardbox.Collection.field(collection, field_ref) do
      nil ->
        {:error, "No field of that name."}

      field ->
        type = present(params["type"]) || field.type
        attrs = %{name: present(params["name"]) || field.name, type: type}
        attrs = put_options(attrs, collection, field, type, params)
        Box.update_field(collection, field.key, attrs, actor: scope)
    end
  end

  # The options a change gives: a field that keeps its type keeps those it
  # is not given; a new type's are made as a new field's.
  defp put_options(attrs, collection, %{type: type} = field, type, params) do
    given =
      case type do
        t when t in ~w(select multi_select status) ->
          case choices(params["choices"]) do
            nil -> %{}
            choices -> %{"choices" => choices}
          end

        "number" ->
          if present(params["format"]),
            do: stringify(options(collection, "number", params)),
            else: %{}

        _ ->
          %{}
      end

    if given == %{}, do: attrs, else: Map.put(attrs, :options, Map.merge(field.options, given))
  end

  # A field that becomes a select, a multi-select or a status with no
  # choices given takes a choice for each value its records have (Cardbox).
  defp put_options(attrs, collection, _field, type, params) do
    retyped =
      if type in ~w(select multi_select status) and choices(params["choices"]) == nil,
        do: %{},
        else: options(collection, type, params)

    case retyped do
      options when options == %{} -> attrs
      options -> Map.put(attrs, :options, options)
    end
  end

  defp stringify(map), do: Map.new(map, fn {key, value} -> {to_string(key), value} end)

  @doc "Deletes a field, and its values in every record: the page's editors may."
  def delete_field(scope, collection, field_ref) do
    case Cardbox.Collection.field(collection, field_ref) do
      nil -> {:error, "No field of that name."}
      field -> Box.delete_field(collection, field.key, actor: scope)
    end
  end

  # The choices given, as Cardbox takes them: a list of names, or of maps
  # (a form's, indexed), without the blank ones; nil if none were given.
  defp choices(nil), do: nil

  defp choices(choices) when is_map(choices) do
    choices
    |> Enum.sort_by(fn {index, _choice} -> to_integer(index) end)
    |> Enum.map(&elem(&1, 1))
    |> choices()
  end

  defp choices(choices) when is_list(choices) do
    for choice <- choices, choice = choice(choice), choice != nil, do: choice
  end

  defp choices(_choices), do: nil

  defp choice(name) when is_binary(name), do: choice(%{"name" => name})

  defp choice(%{} = choice) do
    choice = stringify(choice)

    case String.trim(to_string(choice["name"] || "")) do
      "" ->
        nil

      name ->
        choice
        |> Map.take(~w(id color group))
        |> Map.reject(fn {_key, value} -> value in [nil, ""] end)
        |> Map.put("name", name)
    end
  end

  defp choice(_choice), do: nil

  defp to_integer(index) when is_integer(index), do: index

  defp to_integer(index) do
    case Integer.parse(to_string(index)) do
      {n, _rest} -> n
      :error -> 0
    end
  end

  defp currency(code) when is_binary(code), do: code |> String.trim() |> String.upcase()
  defp currency(_code), do: "EUR"

  defp present(value) when value in [nil, ""], do: nil
  defp present(value), do: value

  defp key_of(nil), do: nil
  defp key_of(field), do: field.key

  @doc "The fields of the database of a type: `{key, name}`, for a form's choices."
  def fields_of(collection, types),
    do: for(field <- collection.fields, field.type in types, do: {field.key, field.name})

  @doc """
  Stores a file for a database's records, as an upload of a page's is
  stored (Storehouse, `Kotoba.Attachments.store/2`: its bytes say what it
  is). Gives what a file field keeps of it.
  """
  def store_file(path, name, content_type \\ nil) do
    case File.stat(path) do
      {:ok, %{size: size}} when size > @max_file ->
        {:error, "#{name} is larger than #{div(@max_file, 1_000_000)} MB."}

      {:ok, _stat} ->
        opts = [
          name: name,
          content_type: content_type || Kotoba.Attachments.content_type(Path.extname(name))
        ]

        case Kotoba.Attachments.store(path, opts) do
          {:ok, node} -> {:ok, file(node)}
          {:error, reason} -> {:error, "#{name} could not be stored (#{inspect(reason)})."}
        end

      {:error, reason} ->
        {:error, "#{name} could not be read (#{inspect(reason)})."}
    end
  end

  defp file(%Kotoba.Nodes.Attachment{} = node) do
    %{
      key: node.key,
      url: node.url,
      name: node.name,
      content_type: node.content_type,
      bytes: node.bytes
    }
    |> then(&if(node.preview, do: Map.put(&1, :preview, node.preview), else: &1))
  end

  @doc "Removes stored files that no record took (after a write that failed)."
  def discard_files(files),
    do: for(%{key: key} <- files, do: Kotoba.Storage.adapter().delete(key))

  @doc """
  Adds files to a record's file field, after those it has: the page's
  editors may. `files` are what `store_file/3` gave.
  """
  def attach(scope, collection, record_id, field_ref, files) do
    with %Cardbox.Field{type: "file"} = field <- Cardbox.Collection.field(collection, field_ref),
         %Cardbox.Record{} = record <- Box.get(collection, record_id) do
      had = Map.get(record.data, field.key) || []

      case Box.update(collection, record.id, %{field.key => had ++ files}, actor: scope) do
        {:ok, record} ->
          {:ok, record}

        {:error, error} ->
          discard_files(files)
          {:error, error}
      end
    else
      _ ->
        discard_files(files)
        {:error, "No such record or file field."}
    end
  end

  @doc "Whether the scope may change the database: its page's editors."
  def editable?(scope, %Page{} = page), do: Pages.allowed?(scope, :edit, page)
end
