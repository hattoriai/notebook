defmodule NotebookWeb.AllActionsLiveTest do
  # Every way a person changes the Notebook is an action an agent can run
  # too (or, for what agents may reach, one only a person runs): the room
  # hears each done, by whoever did it.
  use NotebookWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Jumon.Test
  import Notebook.AccountsFixtures

  alias Issho.Tool.Context
  alias Notebook.Accounts.Scope
  alias Notebook.Cardbox, as: Box
  alias Notebook.{Databases, Pages, Repo, Spaces}

  setup %{conn: conn} do
    hanzo = user_fixture(%{name: "Hattori Hanzo"})
    yuki = user_fixture(%{name: "Yuki Hattori"})
    scope = Scope.for_user(hanzo)
    {:ok, forge} = Spaces.create_team(scope, %{name: "The forge"})
    {:ok, _} = Spaces.add_member(scope, forge, yuki, "commenter")

    {:ok, db} =
      Pages.create(scope, %{"title" => "Orders", "kind" => "database", "space_id" => forge.id})

    collection = Databases.collection(db)
    {:ok, record} = Box.insert(collection, %{"Name" => "The rain blade"}, actor: scope)
    :ok = Issho.Events.subscribe(Notebook.Issho, "page:#{db.id}")

    %{
      conn: log_in_user(conn, hanzo),
      hanzo: hanzo,
      yuki: yuki,
      scope: scope,
      forge: forge,
      db: db,
      collection: collection,
      record: record
    }
  end

  defp ctx(user) do
    Context.new(
      Notebook.Issho,
      %{id: "agent:#{user.id}", name: "Claude Code", kind: :agent},
      on_behalf_of: user
    )
  end

  defp tool(name, args, user), do: Issho.Tools.call(Notebook.Tools.all(), name, args, ctx(user))

  defp done(action) do
    assert_receive {Issho, :event,
                    %Issho.Event{name: "action.done", data: %{action: ^action}} = event}

    event
  end

  # The table's grid, of its view.
  defp grid(view, collection) do
    [id] =
      Regex.run(~r/id="(cardbox-#{collection.id}-[0-9-]+)"/, render(view),
        capture: :all_but_first
      )

    id
  end

  defp grid_config(view, collection) do
    id = grid(view, collection)

    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#" <> id)
    |> LazyHTML.attribute("data-masu")
    |> hd()
    |> JSON.decode!()
  end

  test "a table's cells, rows and deletes are the record actions, as the person", %{
    conn: conn,
    hanzo: hanzo,
    db: db,
    collection: collection,
    record: record
  } do
    hanzo_key = to_string(hanzo.id)
    {:ok, view, _html} = live(conn, ~p"/pages/#{db}")

    assert :ok =
             Masu.Test.edit(view, grid(view, collection), [
               {record.id, "name", "The autumn blade"}
             ])

    assert %{by: %{key: ^hanzo_key}} = done("update_records")
    assert Box.get(collection, record.id).data["name"] == "The autumn blade"

    assert {:ok, [id]} =
             Masu.Test.add_rows(view, grid(view, collection), [%{"name" => "A tantō"}])

    assert %{by: %{key: ^hanzo_key}} = done("add_records")

    assert {:ok, _undo} = Masu.Test.delete_rows(view, grid(view, collection), [id])
    assert %{by: %{key: ^hanzo_key}} = done("delete_records")
    assert Box.get(collection, id) == nil

    # A cell changed since the person saw it is refused, as before.
    assert {:error, [{_id, "name", _message}]} =
             Masu.Test.edit(view, grid(view, collection), [
               {record.id, "name", "Mine", "The rain blade"}
             ])

    # The agent's are the same actions.
    assert {:ok, %{"deleted" => [_]}} =
             tool("delete_records", %{"page_id" => db.id, "ids" => [record.id]}, hanzo)

    assert %{by: %{kind: :agent}} = done("delete_records")
  end

  test "a card moved on the board is the record actions, as the person", %{
    conn: conn,
    db: db,
    collection: collection,
    record: record
  } do
    board = Enum.find(Databases.views(collection), &(&1.type == "board"))
    {:ok, view, _html} = live(conn, ~p"/pages/#{db}")
    view |> element(".database-view-tab", "Board") |> render_click()

    render_hook(view, "db_move", %{
      "v" => 1,
      "ids" => [to_string(record.id)],
      "parent" => "Done",
      "index" => 0
    })

    assert board.id
    done("move_record")
    assert Box.get(collection, record.id).data["status"] == "done"
  end

  test "a page made, moved, archived and restored, by the person and by the agent", %{
    conn: conn,
    hanzo: hanzo,
    forge: forge
  } do
    :ok = Issho.Events.subscribe(Notebook.Issho, "space:#{forge.id}")
    {:ok, view, _html} = live(conn, ~p"/pages/new")

    render_submit(view, "create", %{
      "page" => %{"title" => "Field notes", "place" => "#{forge.id}:"}
    })

    assert %{room: room} = done("create_page")
    assert room == "space:#{forge.id}"
    page = Repo.get_by!(Pages.Page, title: "Field notes")

    :ok = Issho.Events.subscribe(Notebook.Issho, "page:#{page.id}")
    {:ok, view, _html} = live(conn, ~p"/pages/#{page}")
    assert %{"ok" => true} = run(view, :archive_page)
    done("archive_page")
    assert Repo.get!(Pages.Page, page.id).archived_at

    assert {:ok, "Restored Field notes."} = tool("restore_page", %{"page_id" => page.id}, hanzo)
    assert %{by: %{kind: :agent}} = done("restore_page")
    refute Repo.get!(Pages.Page, page.id).archived_at

    private = Spaces.private!(hanzo)

    assert {:ok, "Moved Field notes to Private."} =
             tool("move_page", %{"page_id" => page.id, "space_id" => private.id}, hanzo)

    assert Repo.get!(Pages.Page, page.id).space_id == private.id
  end

  test "a database's fields and views, by the person and by the agent", %{
    conn: conn,
    hanzo: hanzo,
    db: db
  } do
    {:ok, view, _html} = live(conn, ~p"/pages/#{db}")
    view |> element("button", "Field") |> render_click()
    view |> form("#field-form", field: %{name: "Price", type: "number"}) |> render_submit()
    done("add_field")

    view |> element(".database-menu-panel button", "Calendar") |> render_click()
    done("add_view")

    assert {:ok, %{"fields" => fields}} =
             tool(
               "add_field",
               %{"page_id" => db.id, "name" => "Smith", "type" => "person"},
               hanzo
             )

    assert Enum.any?(fields, &(&1["name"] == "Smith"))
  end

  test "a field's options, name and type changed, and the field deleted, by the person and by the agent",
       %{conn: conn, hanzo: hanzo, scope: scope, db: db, collection: collection, record: record} do
    {:ok, view, _html} = live(conn, ~p"/pages/#{db}")

    # A new select, with its options.
    view |> element("button", "Field") |> render_click()
    view |> form("#field-form", field: %{name: "Category", type: "select"}) |> render_change()
    view |> element("#field-form button", "Add an option") |> render_click()
    view |> element("#field-form button", "Add an option") |> render_click()

    view
    |> form("#field-form",
      field: %{
        name: "Category",
        type: "select",
        choices: %{"0" => %{name: "Fiction"}, "1" => %{name: "Non-fiction", color: "blue"}}
      }
    )
    |> render_submit()

    done("add_field")
    collection = Box.get_collection!(collection.id)
    category = Cardbox.Collection.field(collection, "Category")

    assert [%{"name" => "Fiction"}, %{"name" => "Non-fiction", "color" => "blue"}] =
             Cardbox.Field.choices(category)

    {:ok, _} = Box.update(collection, record.id, %{"Category" => "Fiction"}, actor: scope)

    # Renamed, with an option renamed by its id: the record keeps it.
    view |> element("#edit-fields") |> render_click()
    view |> element("#field-category button", "Edit") |> render_click()
    assert has_element?(view, "#field-form input[value='Fiction']")

    view
    |> form("#field-form",
      field: %{
        name: "Kind",
        type: "select",
        choices: %{"0" => %{name: "Literature"}, "1" => %{name: "Non-fiction"}}
      }
    )
    |> render_submit()

    done("update_field")
    collection = Box.get_collection!(collection.id)
    kind = Cardbox.Collection.field(collection, "Kind")
    assert Enum.map(Cardbox.Field.choices(kind), & &1["name"]) == ["Literature", "Non-fiction"]

    assert Cardbox.Record.to_map(Box.get(collection, record.id), collection)["Kind"] ==
             "Literature"

    assert has_element?(view, "#field-category", "Literature")

    # The agent adds an option; the person deletes the field.
    assert {:ok, %{"fields" => _}} =
             tool(
               "update_field",
               %{
                 "page_id" => db.id,
                 "field" => "Kind",
                 "choices" => [
                   %{"name" => "Literature"},
                   %{"name" => "Non-fiction"},
                   %{"name" => "Poetry", "color" => "pink"}
                 ]
               },
               hanzo
             )

    view |> element("#field-category button", "Edit") |> render_click()
    view |> element("#field-form button", "Delete field") |> render_click()
    done("delete_field")
    refute Cardbox.Collection.field(Box.get_collection!(collection.id), "Kind")
    refute has_element?(view, "#field-category")

    assert {:ok, _} =
             tool("delete_field", %{"page_id" => db.id, "field" => "Status"}, hanzo)

    refute Cardbox.Collection.field(Box.get_collection!(collection.id), "Status")
  end

  test "a view's filter, sorts and settings are the view's, for everyone, and it can be deleted",
       %{conn: conn, hanzo: hanzo, scope: scope, db: db, collection: collection} do
    {:ok, _} = Box.insert(collection, %{"Name" => "A tantō", "Status" => "Done"}, actor: scope)
    table = Enum.find(Databases.views(collection), &(&1.type == "table"))
    {:ok, view, _html} = live(conn, ~p"/pages/#{db}")

    # The table has no filters of its own: a filter is the view's. Its
    # columns sort, for the person.
    config = grid_config(view, collection)
    assert config["filterBar"] == false
    assert Enum.all?(config["columns"], &(&1["filterable"] == false))
    assert Enum.any?(config["columns"], & &1["sortable"])

    # A filter, from the bar: Status is Done.
    view |> element("#view-add-filter") |> render_click()
    view |> form("#view-filter-form", draft: %{field: "status", op: "eq"}) |> render_change()

    view
    |> form("#view-filter-form", draft: %{field: "status", op: "eq", value: "done"})
    |> render_submit()

    done("update_view")
    assert has_element?(view, "#filter-0", "Status is Done")

    assert Box.get_view(collection, table.id).query["filter"]["and"] == [
             %{"field" => "status", "op" => "eq", "value" => "done"}
           ]

    {:ok, records} = Box.list(collection, Box.get_view(collection, table.id))
    assert Enum.map(records, & &1.data["name"]) == ["A tantō"]

    # A sort, and the filter taken off.
    view |> element("#view-add-sort") |> render_click()
    view |> form("#view-sort-form", draft: %{field: "name", dir: "desc"}) |> render_submit()
    assert has_element?(view, "#sort-0", "Name ↓")
    view |> element("#filter-0 button") |> render_click()
    refute has_element?(view, "#filter-0")

    assert Box.get_view(collection, table.id).query == %{
             "sort" => [%{"field" => "name", "dir" => "desc"}]
           }

    # The table's settings: a name and its columns.
    view |> element("#view-settings") |> render_click()

    view
    |> form("#view-settings-form",
      view: %{
        name: "All orders",
        shown: %{"name" => "true", "status" => "true", "owner" => "false"}
      }
    )
    |> render_submit()

    table = Box.get_view(collection, table.id)
    assert table.name == "All orders"
    assert "owner" in table.options["hidden"]
    refute "name" in table.options["hidden"]

    # The board's, by the agent; then the person deletes the calendar.
    board = Enum.find(Databases.views(collection), &(&1.type == "board"))

    assert {:ok, %{"options" => %{"card_fields" => ["due"]}}} =
             tool(
               "update_view",
               %{
                 "page_id" => db.id,
                 "view_id" => board.id,
                 "options" => %{"card_fields" => ["due"]}
               },
               hanzo
             )

    calendar = Enum.find(Databases.views(collection), &(&1.type == "calendar"))
    view |> element("#view-#{calendar.id}") |> render_click()
    view |> element("#view-settings") |> render_click()
    view |> element("#view-settings-form button", "Delete view") |> render_click()
    done("delete_view")
    refute has_element?(view, "#view-#{calendar.id}")
    refute Enum.any?(Databases.views(collection), &(&1.type == "calendar"))
  end

  test "a table's columns moved, resized and pinned are the view's, for everyone; a reader's are theirs",
       %{conn: conn, yuki: yuki, db: db, collection: collection} do
    table = Enum.find(Databases.views(collection), &(&1.type == "table"))
    {:ok, view, _html} = live(conn, ~p"/pages/#{db}")
    id = grid(view, collection)

    layout = fn view, params ->
      view |> element("#" <> id) |> render_hook("masu:layout", params)
    end

    layout.(view, %{
      "order" => ["status", "name"],
      "widths" => %{"name" => 320},
      "pinned" => %{"name" => "start"}
    })

    options = Box.get_view(collection, table.id).options
    assert ["status", "name" | _] = options["columns"]
    assert options["widths"]["name"] == 320
    assert options["pinned"] == %{"name" => "start"}

    # The grid stays the same grid, and shows the view's layout.
    assert grid(view, collection) == id
    # (Name pinned to the start shows first.)
    assert [%{"key" => "name", "pinned" => "start", "width" => 320}, %{"key" => "status"} | _] =
             grid_config(view, collection)["columns"]

    # A commenter's layout is theirs, until they leave.
    {:ok, other, _html} = live(log_in_user(build_conn(), yuki), ~p"/pages/#{db}")
    layout.(other, %{"widths" => %{"name" => 120}})
    assert Box.get_view(collection, table.id).options["widths"]["name"] == 320
  end

  test "a page's description, written under its title by the person and by the agent", %{
    conn: conn,
    hanzo: hanzo,
    yuki: yuki,
    db: db
  } do
    {:ok, view, html} = live(conn, ~p"/pages/#{db}")
    assert html =~ "Records with the fields you give them"

    view
    |> form("#page-description", description: "The books on my shelves.")
    |> render_change()

    done("describe_page")
    assert Pages.fetch(db.id).description == "The books on my shelves."

    {:ok, other, _html} = live(log_in_user(build_conn(), yuki), ~p"/pages/#{db}")
    assert has_element?(other, "p#page-description", "The books on my shelves.")

    assert {:ok, _} =
             tool("describe_page", %{"page_id" => db.id, "description" => " "}, hanzo)

    assert Pages.fetch(db.id).description == nil
  end

  test "sharing and agents' access are a person's actions only", %{
    conn: conn,
    hanzo: hanzo,
    yuki: yuki,
    db: db
  } do
    {:ok, view, _html} = live(conn, ~p"/pages/#{db}")
    view |> element("#share-open") |> render_click()

    view
    |> form("#share-dialog-invite", user_id: to_string(yuki.id), role: "editor")
    |> render_submit()

    assert %{data: %{role: "editor"}} = done("share")

    # No agent is given them, nor may run them.
    refute "share" in Enum.map(Notebook.Tools.all(), & &1.name())

    assert {:error, "Only a person does this" <> _} =
             Issho.Action.invoke(
               Notebook.Issho,
               Notebook.Actions.SetAgents,
               %{page_id: db.id, closed: false},
               %{id: "agent:#{hanzo.id}", name: "Claude Code", kind: :agent},
               on_behalf_of: hanzo
             )
             |> then(fn {:error, reason} -> {:error, Issho.Action.message(reason)} end)
  end

  test "an agent finds what it may do on a page, and why not", %{hanzo: hanzo, yuki: yuki, db: db} do
    assert {:ok, %{"actions" => actions}} =
             tool("list_actions", %{"room" => "page:#{db.id}"}, hanzo)

    assert Enum.all?(actions, & &1.allowed)
    assert "update_records" in Enum.map(actions, & &1.name)

    # Yuki comments: her agent may change nothing here, and is told why.
    assert {:ok, %{"actions" => actions}} =
             tool("list_actions", %{"room" => "page:#{db.id}"}, yuki)

    assert Enum.all?(actions, &(not &1.allowed))
  end
end
