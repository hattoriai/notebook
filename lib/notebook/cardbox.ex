defmodule Notebook.Cardbox do
  @moduledoc """
  The collections of database pages (Cardbox). A collection belongs to its
  page (`owner: {"page", id}`): who may change its records, fields and
  views is who may edit the page (`Notebook.Permissions`), and who may
  read it is who may read the page, as the pages context scopes it.
  """
  use Cardbox, repo: Notebook.Repo, pubsub: Notebook.PubSub

  alias Notebook.Accounts.{Scope, User}
  alias Notebook.Cardbox.Repeat
  alias Notebook.Pages

  @impl Cardbox
  def actor_id(%Scope{user: %User{id: id}}), do: "user:#{id}"
  def actor_id(%User{id: id}), do: "user:#{id}"
  def actor_id(_actor), do: nil

  # A relation links to a database the person reads: its titles show.
  @impl Cardbox
  def allow?(%Scope{} = scope, :link_to, %Cardbox.Collection{owner_type: "page", owner_id: id}),
    do: allowed?(scope, :read, id)

  def allow?(%Scope{} = scope, _action, %Cardbox.Collection{owner_type: "page", owner_id: id}),
    do: allowed?(scope, :edit, id)

  def allow?(%Scope{} = scope, :create_collection, %{"owner_type" => "page", "owner_id" => id}),
    do: allowed?(scope, :edit, id)

  def allow?(_actor, _action, _subject), do: false

  # A bill paid that repeats comes back on its rule's next day, with the
  # update (Notebook.Cardbox.Repeat).
  # A record renamed renames its page (Notebook.Databases.record_retitled/2).
  @impl Cardbox
  def after_update(collection, before, record, changed) do
    title = Cardbox.Collection.title_field(collection)
    if title && title.key in changed, do: Notebook.Databases.record_retitled(collection, record)
    {:ok, Repeat.next(collection, before, record, changed)}
  end

  defp allowed?(scope, permission, id) do
    case Pages.fetch(to_id(id)) do
      nil -> false
      page -> Pages.allowed?(scope, permission, page)
    end
  end

  defp to_id(id) when is_integer(id), do: id
  defp to_id(id), do: String.to_integer(to_string(id))
end
