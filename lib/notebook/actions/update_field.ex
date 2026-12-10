defmodule Notebook.Actions.UpdateField do
  @moduledoc false
  use Issho.Action,
    name: "update_field",
    description: """
    Changes a field of a database page, as the person you work for (they
    edit the page): the field by its name or key, and what to change: its
    name, its type (its values are converted), a number's format (and a
    currency's code), whether a person field takes several people, the
    database a field that becomes a relation links to, or the choices of a select, a multi-select or a
    status. Choices are all of the field's choices, in their order, each a
    name and maybe its id (to rename it), color and status group (todo,
    doing, done): a choice left out is removed from the records that had it.
    """,
    annotations: [idempotent: true]

  arg(:page_id, :integer,
    required: true,
    description: "The database page, as list_pages gives it"
  )

  arg(:field, :string, required: true, max_length: 100, description: "The field's name or key")
  arg(:name, :string, min_length: 1, max_length: 60, description: "Its new name")

  arg(:type, {:enum, Enum.map(Notebook.Databases.field_types(), &elem(&1, 0))},
    description: "Its new type"
  )

  arg(:format, {:enum, ["number", "integer", "percent", "currency"]},
    description: "A number's format"
  )

  arg(:currency, :string, max_length: 3, description: ~s(A currency's code, "JPY"))
  arg(:multiple, :boolean, description: "A person field of several people")

  arg(:related_page_id, :integer,
    description: "The database page a field that becomes a relation links to"
  )

  arg(:two_way, :boolean,
    description: "A field that becomes a relation gives its database a field of the links back"
  )

  arg(
    :choices,
    {:array,
     {:object,
      [
        {:name, :string, required: true},
        {:id, :string, description: "The id of a choice it has, to rename it"},
        {:color, {:enum, Cardbox.Choice.colors()}, []},
        {:group, {:enum, Cardbox.Choice.groups()}, description: "A status's group"}
      ]}},
    description: "All the choices of a select, a multi-select or a status"
  )

  alias Notebook.Actions

  @impl Issho.Action
  def target(%{page_id: id}), do: Actions.room(id)

  @impl Issho.Action
  def run(%{page_id: id, field: field} = args, invocation) do
    params =
      for {key, value} <-
            Map.take(args, [
              :name,
              :type,
              :format,
              :currency,
              :choices,
              :multiple,
              :related_page_id,
              :two_way
            ]),
          into: %{},
          do: {to_string(key), value}

    with {:ok, scope, _page, collection} <- Actions.database(id, invocation) do
      case Notebook.Databases.update_field(scope, collection, field, params) do
        {:ok, collection} -> {:ok, collection}
        {:error, error} -> {:error, Actions.error(error)}
      end
    end
  end

  @impl Issho.Action
  def summary(collection), do: Cardbox.describe(collection)

  @impl Issho.Action
  def event(%{page_id: id, field: field}, _collection), do: %{page: id, field: field}
end
