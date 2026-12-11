defmodule Notebook.Databases do
  @moduledoc """
  Database pages: records of one kind with fields people define, seen as
  a table (Masu), a board (Narabe), a calendar (Koyomi), a chart (Fude)
  or a gallery of cards.
  A database page owns a Cardbox collection (`Notebook.Cardbox`); who may
  read and change it is who may read and edit the page.

  A new database starts with a Name, a Status, an Owner, a Due date and
  Tags, and a table, a board, a calendar and a chart; a gallery is added.
  """
  alias Notebook.Accounts.{Scope, User}
  alias Notebook.Cardbox, as: Box
  alias Notebook.{Pages, Spaces}
  alias Notebook.Pages.Page

  import Ecto.Query, only: [from: 2]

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
    {"chart", "Chart", "hero-chart-bar"},
    {"gallery", "Gallery", "hero-photo"}
  ]

  # The views a new database starts with.
  @first_views ~w(table board calendar chart)

  @field_types [
    {"text", "Text"},
    {"number", "Number"},
    {"checkbox", "Checkbox"},
    {"date", "Date"},
    {"select", "Select"},
    {"multi_select", "Multi-select"},
    {"status", "Status"},
    {"person", "Person"},
    {"relation", "Relation"},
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
  `fields`) and its first views: the scope edits the page.
  """
  def create(%Scope{} = scope, %Page{kind: "database"} = page, fields \\ @default_fields) do
    with {:ok, collection} <-
           Box.create_collection(%{name: page.title, owner: {"page", page.id}, fields: fields},
             actor: scope
           ) do
      for {type, name, _icon} <- @view_types,
          type in @first_views,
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

  # A gallery's cards: their cover, the first file (else link) field, and
  # a few fields under their title.
  defp default_options("gallery", collection) do
    cover = field_of(collection, ~w(file)) || field_of(collection, ~w(url))

    %{size: "medium", fit: "cover", shape: "wide", card_fields: card_fields(collection, cover)}
    |> then(&if(cover, do: Map.put(&1, :cover, cover.key), else: &1))
  end

  defp default_options("chart", collection) do
    case field_of(collection, ~w(status select person checkbox)) do
      nil -> :none
      field -> %{kind: "bar", x: field.key, y: "count"}
    end
  end

  # Under a card's title: up to three of its people, days and choices,
  # not the one the board groups by (or the gallery's cover).
  defp card_fields(collection, except) do
    collection.fields
    |> Enum.filter(&(&1.type in ~w(person date select multi_select) and &1.key != key_of(except)))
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

  @doc """
  The databases a relation may link to: those the scope reads, as
  `{page_id, title, collection_id}`.
  """
  def relation_targets(scope) do
    pages = for %Page{kind: "database"} = page <- Pages.list(scope), do: page
    owners = Enum.map(pages, &to_string(&1.id))

    collections =
      from(c in Cardbox.Collection,
        where: c.owner_type == "page" and c.owner_id in ^owners,
        select: {c.owner_id, c.id}
      )
      |> Notebook.Repo.all()
      |> Map.new()

    for page <- pages, id = collections[to_string(page.id)], do: {page.id, page.title, id}
  end

  # The types a column of a file becomes as a new field: those that need
  # nothing more than their values.
  @import_types ~w(text number checkbox date select multi_select status person url email)

  @doc "The types of field a column of an imported file may become."
  def import_types, do: for(t <- @field_types, elem(t, 0) in @import_types, do: t)

  @doc """
  What a file to import holds, before it is imported: its table (its
  headers and rows), and what each column becomes (`Cardbox.Import`):
  the field of its name, or a new field of the type its values have.
  """
  def import_preview(page, collection, csv, opts \\ []) do
    opts = Keyword.put(opts, :people, import_people(page))

    with {:ok, table} <- Cardbox.Import.read(csv, opts),
         do: {:ok, %{table: table, columns: Cardbox.Import.columns(collection, table, opts)}}
  end

  @doc """
  Imports a CSV file's records into a database page's collection, as the
  scope (it edits the page): its columns as `import_preview/4` says, but
  for those `columns` names (`column`), each to `skip`, a `field` of the
  database (by name or key) or a new field's `type`. Gives the records,
  the values left empty (`skipped`, `{row, column, why}`) and the names of
  the fields added.
  """
  def import_csv(scope, page, collection, csv, columns, opts \\ []) do
    with {:ok, %{table: table, columns: guessed}} <- import_preview(page, collection, csv, opts),
         {:ok, columns} <- override(collection, guessed, columns),
         {:ok, result} <-
           Box.import_table(collection, table, columns,
             actor: scope,
             people: import_people(page),
             date_order: opts[:date_order] || :mdy
           ) do
      added =
        for f <- result.collection.fields,
            !Cardbox.Collection.field(collection, f.key),
            do: f.name

      {:ok, %{records: result.records, skipped: result.skipped, fields: added}}
    end
  end

  # The space's members, as an import finds them: by name or email.
  defp import_people(%Page{space_id: space_id}) do
    for member <- Spaces.members(%Notebook.Spaces.Space{id: space_id}),
        do: %{id: "user:#{member.user.id}", name: member.user.name, email: member.user.email}
  end

  # The columns as the person says, over what their names and values say.
  defp override(collection, columns, given) do
    given = Map.new(given, &{String.downcase(to_string(stringify(&1)["column"])), stringify(&1)})

    Enum.reduce_while(columns, {:ok, []}, fn column, {:ok, acc} ->
      case column_as(collection, column, given[String.downcase(column["name"])]) do
        {:ok, column} -> {:cont, {:ok, acc ++ [column]}}
        error -> {:halt, error}
      end
    end)
  end

  defp column_as(_collection, column, nil), do: {:ok, column}
  defp column_as(_collection, column, %{"skip" => true}), do: {:ok, %{column | "skip" => true}}

  defp column_as(collection, column, %{"field" => ref}) when ref not in [nil, ""] do
    case Cardbox.Collection.field(collection, ref) do
      nil -> {:error, "The column #{column["name"]} names no field: #{ref}."}
      field -> {:ok, %{column | "field" => field.key, "skip" => false}}
    end
  end

  defp column_as(_collection, column, %{"type" => type}) when type in @import_types do
    options = if type == column["type"], do: column["options"] || %{}, else: %{}

    {:ok,
     Map.merge(column, %{"field" => nil, "type" => type, "options" => options, "skip" => false})}
  end

  defp column_as(_collection, column, %{"type" => type}) when is_binary(type),
    do: {:error, "The column #{column["name"]} cannot become a new #{type} field."}

  defp column_as(_collection, column, _given), do: {:ok, column}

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
  chart's `kind`, `x`, `y` and `color`, a gallery's `cover` (a file or a
  link field), `card_fields`, `size` (small, medium, large), `fit`
  (cover, contain) and `shape` (wide, square, tall)), and its `query` (its filter and
  sorts, `Cardbox.Query`'s format), which every person who opens it sees.
  """
  def update_view(scope, collection, view_id, params) do
    params = stringify(params)

    case view_of(collection, view_id) do
      nil ->
        {:error, "No such view."}

      view ->
        Box.update_view(collection, view, view_attrs(view, params), actor: scope)
    end
  end

  # A view's new name, its options merged with those it has, its query.
  defp view_attrs(view, params) do
    options =
      if is_map(params["options"]), do: Map.merge(view.options, stringify(params["options"]))

    query = if is_map(params["query"]), do: stringify(params["query"])

    %{name: present(params["name"]), options: options, query: query}
    |> Map.reject(fn {_key, value} -> is_nil(value) end)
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
  checkbox; a person `multiple` for several people; a relation the
  database page it links to (`related_page_id`, one the scope reads),
  and `two_way` for a field of the links back there too (the scope edits
  that page as well).
  """
  def add_field(scope, collection, %{"name" => name, "type" => type} = params) do
    with {:ok, options} <- new_field_options(scope, collection, type, params) do
      Box.add_field(collection, %{name: name, type: type, options: options}, actor: scope)
    end
  end

  defp new_field_options(scope, _collection, "relation", params) do
    case related(scope, params["related_page_id"]) do
      nil ->
        {:error, "A relation links to a database: pick one you can open."}

      related ->
        {:ok, %{collection_id: related.id, two_way: params["two_way"] in [true, "true"]}}
    end
  end

  defp new_field_options(_scope, collection, type, params),
    do: {:ok, options(collection, type, params)}

  # The collection of a database page the scope reads.
  defp related(_scope, id) when id in [nil, ""], do: nil

  defp related(scope, id) do
    case Pages.get(scope, to_integer(id)) do
      %Page{kind: "database"} = page -> collection(page)
      _other -> nil
    end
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

  defp options(_collection, "person", params) do
    if params["multiple"] in [true, "true"], do: %{multiple: true}, else: %{}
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
  `currency`, a person's `multiple`, and the `choices` of a select, a
  multi-select or a status (each a name, and maybe its id, color and
  group: a choice given by its id is renamed, one left out is removed
  from the records that had it). A field that becomes a relation takes
  its `related_page_id` and `two_way`, as a new one; a relation keeps
  the database it links to.
  """
  def update_field(scope, collection, field_ref, params) do
    case Cardbox.Collection.field(collection, field_ref) do
      nil ->
        {:error, "No field of that name."}

      field ->
        type = present(params["type"]) || field.type
        attrs = %{name: present(params["name"]) || field.name, type: type}

        with {:ok, attrs} <- put_relation(scope, attrs, collection, field, type, params) do
          attrs = put_options(attrs, collection, field, type, params)
          Box.update_field(collection, field.key, attrs, actor: scope)
        end
    end
  end

  defp put_relation(scope, attrs, collection, %{type: old}, "relation", params)
       when old != "relation" do
    with {:ok, options} <- new_field_options(scope, collection, "relation", params),
         do: {:ok, Map.put(attrs, :options, options)}
  end

  defp put_relation(_scope, attrs, _collection, _field, _type, _params), do: {:ok, attrs}

  # The options a change gives: a field that keeps its type keeps those it
  # is not given; a new type's are made as a new field's.
  defp put_options(attrs, collection, %{type: type} = field, type, params) do
    case given_options(collection, type, params) do
      given when given == %{} -> attrs
      given -> Map.put(attrs, :options, Map.merge(field.options, given))
    end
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

  # The options a field that keeps its type is given.
  defp given_options(_collection, type, params) when type in ~w(select multi_select status) do
    case choices(params["choices"]) do
      nil -> %{}
      choices -> %{"choices" => choices}
    end
  end

  defp given_options(collection, "number", params) do
    if present(params["format"]),
      do: stringify(options(collection, "number", params)),
      else: %{}
  end

  defp given_options(_collection, "person", %{"multiple" => multiple}),
    do: %{"multiple" => multiple in [true, "true"]}

  defp given_options(_collection, _type, _params), do: %{}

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

  ## A record's page

  @doc "The title of a record: its first text field's value."
  def record_title(collection, record) do
    case Cardbox.Collection.title_field(collection) do
      nil -> "Untitled"
      field -> present(record.data[field.key]) || "Untitled"
    end
  end

  @doc "The page of a database's record, if it has one: `{database_page, record_id}`."
  def record_page(%Page{id: id}, record_id) do
    Notebook.Repo.get_by(Page, record_of_id: id, record_id: to_integer(record_id))
  end

  @doc "The ids of the database's records that have a page, as a MapSet."
  def records_with_pages(%Page{id: id}) do
    from(p in Page, where: p.record_of_id == ^id and is_nil(p.archived_at), select: p.record_id)
    |> Notebook.Repo.all()
    |> MapSet.new()
  end

  @doc """
  A record's page: the one it has, or a new one of a kind (`"text"`,
  `"board"`, `"table"` or `"database"`), titled as the record, in the
  database's place. The database's editors make it; its readers open the
  one it has.
  """
  def open_record(scope, %Page{kind: "database"} = database, record_id, kind \\ "text") do
    collection = collection(database)
    record = record_in(collection, record_id)

    cond do
      record == nil ->
        {:error, "That record is gone."}

      page = record_page(database, record.id) ->
        {:ok, restored(page)}

      not editable?(scope, database) ->
        {:error, "Nothing is written about this record yet."}

      true ->
        new_record_page(scope, database, collection, record, kind)
    end
  end

  defp new_record_page(scope, database, collection, record, kind) do
    attrs = %{
      "title" => String.slice(record_title(collection, record), 0, 160),
      "kind" => kind,
      "space_id" => database.space_id,
      "folder_id" => database.folder_id
    }

    case Pages.create(scope, attrs, record_of: {database, record.id}) do
      # Someone made it meanwhile: theirs.
      {:error, %Ecto.Changeset{}} = error -> record_page(database, record.id) |> made(error)
      result -> result
    end
  end

  defp made(nil, error), do: error
  defp made(page, _error), do: {:ok, page}

  defp record_in(nil, _id), do: nil
  defp record_in(collection, id), do: Box.get(collection, to_integer(id))

  # A record's page archived with its record comes back with it.
  defp restored(%Page{archived_at: nil} = page), do: page

  defp restored(page),
    do: page |> Ecto.Changeset.change(archived_at: nil) |> Notebook.Repo.update!()

  @doc """
  The record of a record's page, and its database: `{database_page,
  collection, record}`, or nil.
  """
  def record_of(%Page{record_of_id: nil}), do: nil
  def record_of(%Page{record_id: nil}), do: nil

  def record_of(%Page{record_of_id: id, record_id: record_id}) do
    with %Page{} = database <- Pages.fetch(id),
         %Cardbox.Collection{} = collection <- collection(database),
         %Cardbox.Record{} = record <- Box.get(collection, record_id) do
      {database, collection, record}
    else
      _ -> nil
    end
  end

  ## Templates

  @doc """
  A database's templates: pages of it with no record, which its new
  records may start from (their values, and a copy of the page).
  """
  def templates(%Page{id: id}) do
    from(p in Page,
      where: p.record_of_id == ^id and is_nil(p.record_id) and is_nil(p.archived_at),
      order_by: [p.title, p.id]
    )
    |> Notebook.Repo.all()
  end

  @doc "Whether the page is a database's template."
  def template?(%Page{record_of_id: id, record_id: nil}) when is_integer(id), do: true
  def template?(_page), do: false

  @doc "A template of the database, by id, or nil."
  def template(%Page{id: id}, template_id) do
    case Notebook.Repo.get_by(Page, id: to_integer(template_id), record_of_id: id) do
      %Page{record_id: nil, archived_at: nil} = template -> template
      _ -> nil
    end
  end

  @doc "The database of a template, and its collection: `{database, collection}`, or nil."
  def template_of(%Page{record_of_id: id, record_id: nil}) when is_integer(id) do
    with %Page{} = database <- Pages.fetch(id),
         %Cardbox.Collection{} = collection <- collection(database) do
      {database, collection}
    else
      _ -> nil
    end
  end

  def template_of(_page), do: nil

  @template_kinds ~w(text board)

  @doc """
  A new template of the database: a text (or a board) its editors write
  as its records' pages should start.
  """
  def new_template(scope, %Page{kind: "database"} = database, kind \\ "text")
      when kind in @template_kinds do
    attrs = %{
      "title" => "New template",
      "kind" => kind,
      "space_id" => database.space_id,
      "folder_id" => database.folder_id
    }

    Pages.create(scope, attrs, record_of: {database, nil})
  end

  @doc """
  A template's value of a field, for its new records: cast as the field
  takes it, or nil to leave it empty. The database's editors set them.
  """
  def set_template_value(scope, %Page{} = template, key, value) do
    with {database, collection} <- template_of(template),
         :ok <- Pages.authorize(scope, :edit, database),
         %Cardbox.Field{} = field <- Cardbox.Collection.field(collection, key),
         {:ok, value} <- template_cast(field, value) do
      values =
        if value in [nil, []],
          do: Map.delete(template.template_values || %{}, field.key),
          else: Map.put(template.template_values || %{}, field.key, value)

      template |> Ecto.Changeset.change(template_values: values) |> Notebook.Repo.update()
    else
      nil -> {:error, "No such template or field."}
      error -> error
    end
  end

  defp template_cast(field, value) do
    case Cardbox.Type.cast(field, value) do
      {:error, message} when is_binary(message) -> {:error, "#{field.name} #{message}."}
      result -> result
    end
  end

  @doc """
  A new record of the database from one of its templates: the
  template's values (of the fields it still has), and a page that is a
  copy of the template's (its text as it stands, or its board), titled
  as the record. `{:ok, record, page}`.
  """
  def new_record_from_template(scope, %Page{kind: "database"} = database, %Page{} = template) do
    with %Cardbox.Collection{} = collection <- collection(database),
         true <- template.record_of_id == database.id and template.record_id == nil,
         :ok <- Pages.authorize(scope, :edit, database),
         values = Map.take(template.template_values || %{}, Enum.map(collection.fields, & &1.key)),
         {:ok, [record]} <- Box.insert_all(collection, [values], actor: scope),
         {:ok, page} <- new_record_page(scope, database, collection, record, template.kind) do
      {:ok, record, copy_template(template, page)}
    else
      false -> {:error, "That template is of another database."}
      nil -> {:error, "That page is not a database."}
      error -> error
    end
  end

  @doc """
  A record's page from a template, for a record that has none: a copy of
  the template's page, and the template's values in the fields the record
  leaves empty. `{:ok, page}`.
  """
  def record_page_from_template(scope, %Page{kind: "database"} = database, record_id, template) do
    collection = collection(database)
    record = record_in(collection, record_id)

    cond do
      record == nil ->
        {:error, "That record is gone."}

      not template?(template) or template.record_of_id != database.id ->
        {:error, "That template is of another database."}

      page = record_page(database, record.id) ->
        {:ok, restored(page)}

      true ->
        with :ok <- Pages.authorize(scope, :edit, database),
             {:ok, record} <- fill(scope, collection, record, template),
             {:ok, page} <- new_record_page(scope, database, collection, record, template.kind) do
          {:ok, copy_template(template, page)}
        end
    end
  end

  # The template's values of the fields a record leaves empty.
  defp fill(scope, collection, record, template) do
    values =
      for field <- collection.fields,
          Map.has_key?(template.template_values || %{}, field.key),
          record.data[field.key] in [nil, "", []],
          into: %{},
          do: {field.key, template.template_values[field.key]}

    if values == %{},
      do: {:ok, record},
      else: Box.update(collection, record.id, values, actor: scope)
  end

  defp copy_template(%Page{kind: "text"} = template, page) do
    page
    |> Ecto.Changeset.change(body: Notebook.CollabStore.content(template))
    |> Notebook.Repo.update!()
  end

  defp copy_template(%Page{kind: "board", board: board}, page) when is_map(board),
    do: page |> Ecto.Changeset.change(board: board) |> Notebook.Repo.update!()

  defp copy_template(_template, page), do: page

  @doc false
  # A record's page renamed (Pages.update/3): its record takes the title.
  def retitle_record(scope, %Page{} = page) do
    with {_database, collection, record} <- record_of(page),
         %Cardbox.Field{} = field <- Cardbox.Collection.title_field(collection),
         false <- record.data[field.key] == page.title do
      Box.update(collection, record.id, %{field.key => page.title}, actor: scope)
    end

    :ok
  end

  @doc false
  # A record renamed (Notebook.Cardbox.after_update/4): its page takes the
  # title.
  def record_retitled(%Cardbox.Collection{owner_type: "page", owner_id: id} = collection, record) do
    title = String.slice(record_title(collection, record), 0, 160)

    with %Page{} = page <- record_page(%Page{id: to_integer(id)}, record.id),
         false <- page.title == title,
         {:ok, page} <- page |> Ecto.Changeset.change(title: title) |> Notebook.Repo.update() do
      Pages.changed(page)
    end

    :ok
  end

  def record_retitled(_collection, _record), do: :ok

  @doc false
  # Records deleted: their pages go to the Archive, and come back with an
  # undo (open_record/4 restores them).
  def records_deleted(%Page{id: id}, record_ids) do
    from(p in Page, where: p.record_of_id == ^id and p.record_id in ^record_ids)
    |> Notebook.Repo.update_all(set: [archived_at: DateTime.utc_now(:second)])

    :ok
  end

  @doc "Whether the scope may change the database: its page's editors."
  def editable?(scope, %Page{} = page), do: Pages.allowed?(scope, :edit, page)
end
