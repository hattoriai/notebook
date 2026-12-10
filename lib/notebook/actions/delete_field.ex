defmodule Notebook.Actions.DeleteField do
  @moduledoc false
  use Issho.Action,
    name: "delete_field",
    description: """
    Deletes a field of a database page, and its values in every record, as
    the person you work for (they edit the page): the field by its name or
    key. It cannot be undone: ask before you delete a field with values.
    """,
    annotations: [destructive: true]

  arg(:page_id, :integer,
    required: true,
    description: "The database page, as list_pages gives it"
  )

  arg(:field, :string, required: true, max_length: 100, description: "The field's name or key")

  alias Notebook.Actions

  @impl Issho.Action
  def target(%{page_id: id}), do: Actions.room(id)

  @impl Issho.Action
  def run(%{page_id: id, field: field}, invocation) do
    with {:ok, scope, _page, collection} <- Actions.database(id, invocation) do
      case Notebook.Databases.delete_field(scope, collection, field) do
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
