defmodule NotebookWeb.RecordPagesLiveTest do
  # A database's record opens as a page of its own, of any kind.
  use NotebookWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Notebook.AccountsFixtures

  alias Issho.Tool.Context
  alias Notebook.Accounts.Scope
  alias Notebook.Cardbox, as: Box
  alias Notebook.{Databases, Pages, Sharing, Spaces}

  setup %{conn: conn} do
    hanzo = user_fixture(%{name: "Hattori Hanzo"})
    yuki = user_fixture(%{name: "Yuki Hattori"})
    scope = Scope.for_user(hanzo)
    {:ok, forge} = Spaces.create_team(scope, %{name: "The forge"})

    {:ok, books} =
      Pages.create(scope, %{"title" => "Books", "kind" => "database", "space_id" => forge.id})

    collection = Databases.collection(books)
    {:ok, record} = Box.insert(collection, %{"Name" => "In Praise of Shadows"}, actor: scope)

    %{
      conn: log_in_user(conn, hanzo),
      hanzo: hanzo,
      yuki: yuki,
      scope: scope,
      books: books,
      collection: collection,
      record: record,
      forge: forge
    }
  end

  test "an editor opens a record with no page, chooses its kind, and opens the same page after",
       %{conn: conn, books: books, record: record} do
    {:ok, view, html} = live(conn, ~p"/pages/#{books}/records/#{record.id}")
    assert html =~ "In Praise of Shadows"
    assert has_element?(view, "#record-kind-board")

    {:error, {:live_redirect, %{to: path}}} =
      view |> element("#record-kind-board") |> render_click()

    page = Databases.record_page(books, record.id)
    assert page.kind == "board"
    assert page.title == "In Praise of Shadows"
    assert path == ~p"/pages/#{page}"

    # Opened again, it is the same page.
    assert {:error, {:live_redirect, %{to: ^path}}} =
             live(conn, ~p"/pages/#{books}/records/#{record.id}")

    # It is not in the sidebar; its record's fields are on it.
    {:ok, page_view, _html} = live(conn, path)
    refute has_element?(page_view, ".sidebar a", "In Praise of Shadows")
    assert has_element?(page_view, "#record-database", "Books")
    assert has_element?(page_view, "#record-fields-form input[name='record[name]']")
  end

  test "a percent number shows as the percentage it holds, and money in its currency",
       %{
         conn: conn,
         scope: scope,
         yuki: yuki,
         forge: forge,
         books: books,
         collection: c,
         record: record
       } do
    {:ok, c} =
      Box.add_field(c, %{name: "Read", type: "number", options: %{format: "percent"}},
        actor: scope
      )

    {:ok, c} =
      Box.add_field(
        c,
        %{name: "Price", type: "number", options: %{format: "currency", currency: "JPY"}},
        actor: scope
      )

    {:ok, _} = Box.update(c, record.id, %{"Read" => 50, "Price" => 380_000}, actor: scope)

    {:error, {:live_redirect, %{to: path}}} =
      live(conn, ~p"/pages/#{books}/records/#{record.id}")
      |> elem(1)
      |> element("#record-kind-text")
      |> render_click()

    {:ok, view, _html} = live(conn, path)
    assert has_element?(view, "#record-field-read input[value='50']")
    assert has_element?(view, "#record-field-read .record-unit", "%")
    assert has_element?(view, "#record-field-price .record-unit", "JPY")

    {:ok, _} = Spaces.add_member(scope, forge, yuki, "commenter")
    {:ok, reader, _html} = live(log_in_user(build_conn(), yuki), path)
    assert render(element(reader, "#record-field-read")) =~ "50%"
    assert render(element(reader, "#record-field-price")) =~ "380,000 JPY"
  end

  test "the record's page and the record keep one title, and its fields change from the page",
       %{conn: conn, scope: scope, books: books, collection: collection, record: record} do
    {:ok, page} = Databases.open_record(scope, books, record.id, "text")
    {:ok, view, _html} = live(conn, ~p"/pages/#{page}")

    view
    |> form("#record-fields-form", record: %{status: "done"})
    |> render_change(%{"_target" => ["record", "status"]})

    assert Box.get(collection, record.id).data["status"] == "done"

    # The record renamed renames its page; the page renamed, its record.
    {:ok, _} = Box.update(collection, record.id, %{"Name" => "Shadows"}, actor: scope)
    assert Pages.fetch(page.id).title == "Shadows"

    {:ok, _} = Pages.update(scope, Pages.fetch(page.id), %{"title" => "In Praise of Shadows"})
    assert Box.get(collection, record.id).data["name"] == "In Praise of Shadows"
  end

  test "a record's page links records of another database, and ticks several people",
       %{
         conn: conn,
         scope: scope,
         yuki: yuki,
         forge: forge,
         books: books,
         collection: collection,
         record: record
       } do
    {:ok, _} = Spaces.add_member(scope, forge, yuki, "commenter")

    {:ok, authors} =
      Pages.create(scope, %{"title" => "Authors", "kind" => "database", "space_id" => forge.id})

    {:ok, tanizaki} =
      Box.insert(Databases.collection(authors), %{"Name" => "Jun'ichirō Tanizaki"}, actor: scope)

    {:ok, collection} =
      Databases.add_field(scope, collection, %{
        "name" => "Writers",
        "type" => "relation",
        "related_page_id" => authors.id
      })

    {:ok, _} =
      Databases.add_field(scope, collection, %{
        "name" => "Readers",
        "type" => "person",
        "multiple" => "true"
      })

    {:ok, page} = Databases.open_record(scope, books, record.id, "text")
    {:ok, view, _html} = live(conn, ~p"/pages/#{page}")

    # The picker searches the database it links to; the form saves what is ticked.
    view |> element("#record-relation-writers-search") |> render_keyup(%{"value" => "Tani"})
    assert has_element?(view, "#record-relation-writers button", "Jun'ichirō Tanizaki")
    view |> element("#record-relation-writers button") |> render_click()
    assert has_element?(view, "#record-relation-writers input[checked][value='#{tanizaki.id}']")

    view
    |> form("#record-fields-form")
    |> render_change(%{
      "_target" => ["record", "writers"],
      "record" => %{"writers" => ["", "#{tanizaki.id}"]}
    })

    assert Box.get(collection, record.id).data["writers"] == [tanizaki.id]
    assert render(element(view, "#record-field-writers")) =~ "Tanizaki"

    view
    |> form("#record-fields-form")
    |> render_change(%{
      "_target" => ["record", "readers"],
      "record" => %{"readers" => ["", "user:#{yuki.id}"]}
    })

    assert Box.get(collection, record.id).data["readers"] == ["user:#{yuki.id}"]

    # A reader sees the titles and the names.
    {:ok, reader, _html} = live(log_in_user(build_conn(), yuki), ~p"/pages/#{page}")
    assert render(element(reader, "#record-field-writers")) =~ "Tanizaki"
    assert render(element(reader, "#record-field-readers")) =~ "Yuki Hattori"
  end

  test "a record's page has its database's people, and goes to the Archive with its record",
       %{scope: scope, yuki: yuki, books: books, record: record} do
    {:ok, page} = Databases.open_record(scope, books, record.id, "text")
    yuki_scope = Scope.for_user(yuki)
    refute Pages.get(yuki_scope, page.id)

    # The database shared with Yuki: its record's page too.
    {:ok, _} = Sharing.share(scope, books, yuki, "viewer")
    assert Pages.get(yuki_scope, page.id)
    refute Pages.allowed?(yuki_scope, :edit, page)
    assert {:error, _} = Databases.open_record(yuki_scope, books, record.id + 1, "text")

    ctx =
      Context.new(
        Notebook.Issho,
        %{id: "agent:#{scope.user.id}", name: "Claude Code", kind: :agent},
        on_behalf_of: scope.user
      )

    assert {:ok, _} =
             Issho.Tools.call(
               Notebook.Tools.all(),
               "delete_records",
               %{"page_id" => books.id, "ids" => [record.id]},
               ctx
             )

    assert Pages.fetch(page.id).archived_at
  end

  test "the table's rows and the board's cards open their record",
       %{conn: conn, books: books, collection: collection, record: record} do
    {:ok, view, html} = live(conn, ~p"/pages/#{books}")
    assert html =~ "Open"

    board = Enum.find(Databases.views(collection), &(&1.type == "board"))
    view |> element("#view-#{board.id}") |> render_click()

    assert has_element?(
             view,
             "#open-record-#{record.id}[href='/pages/#{books.slug}/records/#{record.id}']"
           )
  end

  test "a template: made from the database, its values set on it, and records started from it",
       %{conn: conn, scope: scope, books: books, collection: collection, record: record} do
    {:ok, view, _html} = live(conn, ~p"/pages/#{books}")
    assert has_element?(view, "#templates-menu", "A template is a page")

    {:error, {:live_redirect, %{to: path}}} = view |> element("#new-template") |> render_click()
    [template] = Databases.templates(books)
    assert path == ~p"/pages/#{template}"

    # On it, the values its records start with.
    {:ok, template_view, _html} = live(conn, path)
    assert has_element?(template_view, ".record-of-head", "A template of")
    refute has_element?(template_view, ".sidebar a", "New template")
    owner = Cardbox.Collection.field(collection, "Owner").key

    template_view
    |> form("#record-fields-form")
    |> render_change(%{
      "_target" => ["record", owner],
      "record" => %{owner => "user:#{scope.user.id}"}
    })

    assert Databases.template(books, template.id).template_values == %{
             owner => "user:#{scope.user.id}"
           }

    {:ok, _} = Pages.update(scope, template, %{"title" => "A review"})

    # A new record from it opens its page.
    {:ok, view, _html} = live(conn, ~p"/pages/#{books}")

    {:error, {:live_redirect, %{to: path}}} =
      view |> element("#from-template-#{template.id}") |> render_click()

    {:ok, page_view, _html} = live(conn, path)
    assert has_element?(page_view, "#record-database", "Books")
    assert has_element?(page_view, "#record-fields-form option[selected]", "Hattori Hanzo")

    # A record with no page may start from it.
    {:ok, view, _html} = live(conn, ~p"/pages/#{books}/records/#{record.id}")

    {:error, {:live_redirect, %{to: path}}} =
      view |> element("#record-template-#{template.id}", "A review") |> render_click()

    assert path == ~p"/pages/#{Databases.record_page(books, record.id)}"
    assert Box.get(collection, record.id).data[owner] == "user:#{scope.user.id}"
  end
end
