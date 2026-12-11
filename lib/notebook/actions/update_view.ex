defmodule Notebook.Actions.UpdateView do
  @moduledoc false
  use Issho.Action,
    name: "update_view",
    description: """
    Changes a view of a database page, as the person you work for (they
    edit the page), for everyone who opens it: its name, its options (a
    board's group_by field and the card_fields its cards show, a calendar's
    date_field, a table's hidden fields, a chart's kind, x, y and color, a
    gallery's cover (a file or a link field), card_fields, size (small,
    medium, large), fit (cover, contain) and shape (wide, square, tall: a
    book's cover); fields by key or name) and its query: the records it shows and their
    order, as {"filter": {"and": [{"field": "Category", "op": "eq",
    "value": "Fiction"}]}, "sort": [{"field": "Title", "dir": "asc"}]}
    (read_database gives each field's operators). A query given replaces
    the view's.
    """,
    annotations: [idempotent: true]

  arg(:page_id, :integer,
    required: true,
    description: "The database page, as list_pages gives it"
  )

  arg(:view_id, :integer, required: true, description: "The view, as read_database gives it")
  arg(:name, :string, min_length: 1, max_length: 60, description: "Its new name")
  arg(:options, :any, description: "Options of its type, merged with those it has")
  arg(:query, :any, description: "Its filter and sorts")

  alias Notebook.Actions

  @impl Issho.Action
  def target(%{page_id: id}), do: Actions.room(id)

  @impl Issho.Action
  def run(%{page_id: id, view_id: view_id} = args, invocation) do
    params = Map.take(args, [:name, :options, :query])

    with {:ok, scope, _page, collection} <- Actions.database(id, invocation) do
      case Notebook.Databases.update_view(scope, collection, view_id, params) do
        {:ok, view} -> {:ok, view}
        {:error, error} -> {:error, Actions.error(error)}
      end
    end
  end

  @impl Issho.Action
  def summary(view),
    do: %{
      "view" => view.name,
      "id" => view.id,
      "type" => view.type,
      "options" => view.options,
      "query" => view.query
    }

  @impl Issho.Action
  def event(%{page_id: id, view_id: view_id}, _view), do: %{page: id, view: view_id}
end
