defmodule Notebook.Actions.AddRecordFromTemplate do
  @moduledoc false
  use Issho.Action,
    name: "add_record_from_template",
    description: """
    Adds a record to a database page from one of its templates, as the
    person you work for (they edit the page): the record takes the
    template's values, and its page is a copy of the template's page.
    read_database lists the templates. Gives the record, with its id, and
    its page's id.
    """

  arg(:page_id, :integer,
    required: true,
    description: "The database page, as list_pages gives it"
  )

  arg(:template_id, :integer,
    required: true,
    description: "The template, as read_database lists it"
  )

  alias Notebook.{Actions, Databases}

  @impl Issho.Action
  def target(%{page_id: id}), do: Actions.room(id)

  @impl Issho.Action
  def run(%{page_id: id, template_id: template_id}, invocation) do
    with {:ok, scope, page} <- Actions.page(id, invocation),
         %Cardbox.Collection{} = collection <- Databases.collection(page),
         {:template, %Notebook.Pages.Page{} = template} <-
           {:template, Databases.template(page, template_id)},
         {:ok, record, record_page} <- Databases.new_record_from_template(scope, page, template) do
      {:ok, {collection, record, record_page}}
    else
      nil -> {:error, "That page is not a database."}
      {:template, nil} -> {:error, "That database has no such template."}
      error -> error
    end
  end

  @impl Issho.Action
  def summary({collection, record, page}),
    do: %{"record" => Notebook.Tools.Databases.record(collection, record), "page" => page.id}

  @impl Issho.Action
  def event(%{page_id: id}, {_collection, _record, page}), do: %{page: id, record_page: page.id}
end
