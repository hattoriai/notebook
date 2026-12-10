defmodule Notebook.Actions.DescribePage do
  @moduledoc false
  use Issho.Action,
    name: "describe_page",
    description: """
    Gives a page its description, the lines under its title that say what
    it is for, as the person you work for (they edit it). An empty one
    takes it off.
    """,
    annotations: [idempotent: true]

  arg(:page_id, :integer, required: true, description: "The page, as list_pages gives it")
  arg(:description, :string, required: true, max_length: 1000)

  alias Notebook.Actions

  @impl Issho.Action
  def target(%{page_id: id}), do: Actions.room(id)

  @impl Issho.Action
  def run(%{page_id: id, description: description}, invocation) do
    with {:ok, scope, page} <- Actions.page(id, invocation) do
      case Notebook.Pages.update(scope, page, %{"description" => description}) do
        {:ok, page} -> {:ok, page}
        {:error, reason} -> {:error, Actions.error(reason)}
      end
    end
  end

  @impl Issho.Action
  def summary(%{description: nil}), do: "The description is off."
  def summary(page), do: "Described: #{page.description}"

  @impl Issho.Action
  def event(%{page_id: id}, _page), do: %{page: id}
end
