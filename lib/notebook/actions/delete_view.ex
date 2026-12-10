defmodule Notebook.Actions.DeleteView do
  @moduledoc false
  use Issho.Action,
    name: "delete_view",
    description: """
    Deletes a view of a database page, as the person you work for (they
    edit the page): its records stay, and the other views show them. A
    database keeps one view at least.
    """,
    annotations: [destructive: true]

  arg(:page_id, :integer,
    required: true,
    description: "The database page, as list_pages gives it"
  )

  arg(:view_id, :integer, required: true, description: "The view, as read_database gives it")

  alias Notebook.Actions

  @impl Issho.Action
  def target(%{page_id: id}), do: Actions.room(id)

  @impl Issho.Action
  def run(%{page_id: id, view_id: view_id}, invocation) do
    with {:ok, scope, _page, collection} <- Actions.database(id, invocation) do
      case Notebook.Databases.delete_view(scope, collection, view_id) do
        {:ok, view} -> {:ok, view}
        {:error, error} -> {:error, Actions.error(error)}
      end
    end
  end

  @impl Issho.Action
  def summary(view), do: %{"deleted" => view.name, "id" => view.id}

  @impl Issho.Action
  def event(%{page_id: id, view_id: view_id}, _view), do: %{page: id, view: view_id}
end
