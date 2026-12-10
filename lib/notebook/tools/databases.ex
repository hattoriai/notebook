defmodule Notebook.Tools.Databases do
  @moduledoc """
  An agent's tool to read database pages (Cardbox): a database's fields,
  views and records, as the person it works for. It changes them as a
  person does, with the Notebook's actions (`Notebook.Actions`: add,
  update, delete and move records, add a field or a view).
  Who may read a database and who may change it is who may read and edit
  its page.
  """
  alias Notebook.{Databases, Pages}

  @doc "The scope, the page and its collection of a database page the agent's person reads."
  def open(ctx, page_id) do
    with {:scope, %{} = scope} <- {:scope, Notebook.Tools.scope(ctx)},
         {:page, %{kind: "database"} = page} <- {:page, Pages.get(scope, page_id)},
         {:collection, %{} = collection} <- {:collection, Databases.collection(page)} do
      {:ok, scope, page, collection}
    else
      {:scope, nil} ->
        {:error,
         "Databases are read for a person: connect as one (see the Notebook's Agents page)."}

      {_missing, _} ->
        {:error,
         "No database page of that id that the person you work for may read: list_pages gives them."}
    end
  end

  @doc "A record as an agent reads it: its values by field name, and its id."
  def record(collection, record), do: Cardbox.Record.to_map(record, collection)

  @doc "What went wrong in a write, in words a model reads."
  def error(%Cardbox.Error{reason: :unauthorized}),
    do: {:error, "The person you work for may not change this database: they read its page only."}

  def error(%Cardbox.Error{message: message}), do: {:error, message}
  def error(other), do: {:error, inspect(other)}

  @doc "Whether the scope may change the page's database."
  def editable?(scope, page), do: Databases.editable?(scope, page)

  @doc """
  The values of a write with the files an agent sends stored: in a file
  field, a file with `data` (its bytes in base64) and a `name` is stored
  as an upload is, and becomes what the field keeps; a file as
  read_database gives it stays as it is. Gives the values and the files
  stored, to discard if the write fails.
  """
  def store_files(collection, values) when is_map(values) do
    Enum.reduce_while(values, {:ok, %{}, []}, &store_value(collection, &1, &2))
  end

  def store_files(_collection, values), do: {:ok, values, []}

  defp store_value(collection, {ref, value}, {:ok, acc, stored}) do
    case Cardbox.Collection.field(collection, to_string(ref)) do
      %Cardbox.Field{type: "file"} ->
        case files(List.wrap(value)) do
          {:ok, files, new} -> {:cont, {:ok, Map.put(acc, ref, files), stored ++ new}}
          {:error, message} -> {:halt, discard(stored, message)}
        end

      _ ->
        {:cont, {:ok, Map.put(acc, ref, value), stored}}
    end
  end

  @doc "`store_files/2` of each record's values: all stored, or none."
  def store_all(collection, records) do
    Enum.reduce_while(records, {:ok, [], []}, fn values, {:ok, done, stored} ->
      case store_files(collection, values) do
        {:ok, values, new} -> {:cont, {:ok, done ++ [values], stored ++ new}}
        {:error, message} -> {:halt, discard(stored, message)}
      end
    end)
  end

  defp files(list) do
    Enum.reduce_while(list, {:ok, [], []}, &add_file/2)
  end

  defp add_file(%{"data" => data} = file, {:ok, files, stored}) do
    case store(data, file["name"], file["content_type"]) do
      {:ok, file} -> {:cont, {:ok, files ++ [file], [file | stored]}}
      {:error, message} -> {:halt, discard(stored, message)}
    end
  end

  defp add_file(file, {:ok, files, stored}), do: {:cont, {:ok, files ++ [file], stored}}

  defp store(_data, name, _type) when not is_binary(name) or name == "",
    do:
      {:error,
       "A file sent with its data needs its name: {\"name\": \"edp-2026-11.pdf\", \"data\": \"...\"}"}

  defp store(data, name, content_type) when is_binary(data) do
    max = Databases.max_file()
    data = data |> String.replace(~r/\Adata:[^,]*;base64,/, "") |> String.replace(~r/\s+/, "")

    with true <-
           byte_size(data) <= div(max + 2, 3) * 4 ||
             {:error, "#{name} is larger than #{div(max, 1_000_000)} MB."},
         {:ok, bytes} <- decode(data, name) do
      path = Path.join(System.tmp_dir!(), "notebook-file-#{System.unique_integer([:positive])}")

      try do
        File.write!(path, bytes)
        Databases.store_file(path, name, content_type)
      after
        File.rm(path)
      end
    end
  end

  defp store(_data, name, _type), do: {:error, "#{name}'s data is its bytes in base64."}

  defp decode(data, name) do
    case Base.decode64(data) do
      {:ok, ""} -> {:error, "#{name} is empty."}
      {:ok, bytes} -> {:ok, bytes}
      :error -> {:error, "#{name}'s data is not base64."}
    end
  end

  defp discard(stored, message) do
    Databases.discard_files(stored)
    {:error, message}
  end
end

defmodule Notebook.Tools.ReadDatabase do
  @moduledoc false
  use Issho.Tool,
    name: "read_database",
    description: """
    A database page's fields (each one's key, name, type, choices and the
    operators it filters by), its views, the people a person field takes,
    its templates (for add_record_from_template), and its records: those of a view when you name one, or all of them,
    filtered when you give a filter. A record's values are by field name;
    a person is their id (`user:7`), a choice its name, a day
    `2026-10-25`, a file field its files (each its name, url and type),
    a repeat field its rule (`FREQ=MONTHLY`). Read it before add_records
    and update_records.
    """,
    annotations: [read_only: true, idempotent: true]

  arg(:page_id, :integer,
    required: true,
    description: "The database page, as list_pages gives it"
  )

  arg(:view, :string, description: "The name of one of its views: its records, in its order")

  arg(:filter, :any,
    description: """
    A filter of the records, as Cardbox takes one: {"field": "Status",
    "op": "eq", "value": "Forging"}, or {"and": [...]} / {"or": [...]}.
    "me" is the person you work for.
    """
  )

  arg(:limit, :integer,
    min: 1,
    max: 500,
    description: "At most this many records (100 unless given)"
  )

  alias Notebook.Cardbox, as: Box
  alias Notebook.Databases
  alias Notebook.Tools.Databases, as: T

  @impl true
  def call(args, ctx) do
    with {:ok, scope, page, collection} <- T.open(ctx, args.page_id),
         {:ok, query} <- query(collection, args[:view], args[:filter]),
         {:ok, records} <-
           Box.list(collection, query, me: Databases.me(scope), limit: args[:limit] || 100) do
      {:ok,
       Cardbox.describe(collection)
       |> Map.merge(%{
         "page" => page.id,
         "editable" => T.editable?(scope, page),
         "views" =>
           for(
             view <- Databases.views(collection),
             do: %{
               "id" => view.id,
               "name" => view.name,
               "type" => view.type,
               "options" => view.options,
               "query" => view.query
             }
           ),
         "people" => Databases.people(page),
         "templates" =>
           for(
             template <- Databases.templates(page),
             do: %{"id" => template.id, "title" => template.title, "kind" => template.kind}
           ),
         "records" => Enum.map(records, &T.record(collection, &1))
       })}
    else
      {:error, %Cardbox.Error{} = error} -> T.error(error)
      {:error, message} -> {:error, message}
    end
  end

  # The view's query, the filter given within it.
  defp query(collection, view_name, filter) do
    view = view_name && Enum.find(Databases.views(collection), &(&1.name == view_name))

    cond do
      view_name && is_nil(view) ->
        {:error, "No view of that name: read_database without one lists them."}

      is_nil(filter) ->
        {:ok, view}

      true ->
        wire = (view && view.query) || %{}
        filters = Enum.reject([wire["filter"], filter], &is_nil/1)
        {:ok, Map.put(wire, "filter", %{"and" => filters})}
    end
  end
end
