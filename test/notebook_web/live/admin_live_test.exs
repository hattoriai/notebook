defmodule NotebookWeb.AdminLiveTest do
  # The store is the node's (Storehouse's config): these run alone.
  use NotebookWeb.ConnCase, async: false
  use Oban.Testing, repo: Notebook.Repo, engine: Oban.Engines.Lite

  import Phoenix.LiveViewTest
  import Notebook.AccountsFixtures

  alias Notebook.Accounts.{Scope, UserIdentity}
  alias Notebook.{FakeS3, Repo, Storage}

  setup do
    on_exit(fn ->
      Application.put_env(:storehouse, :adapter, Storehouse.Local)
      Application.delete_env(:storehouse, Storehouse.S3)
    end)

    %{
      admin: user_fixture(%{name: "Hattori Hanzo", admin: true}),
      yuki: user_fixture(%{name: "Yuki Hattori"}),
      bucket: FakeS3.start!()
    }
  end

  defp local_file(text) do
    key = "2026/10/#{System.unique_integer([:positive])}-plan.txt"
    path = Path.join(System.tmp_dir!(), Path.basename(key))
    File.write!(path, text)
    {:ok, _url} = Storehouse.Local.put(key, path, %{content_type: "text/plain"})
    on_exit(fn -> Storehouse.Local.delete(key) end)
    key
  end

  test "only an admin sees the notebook's settings", %{conn: conn, yuki: yuki} do
    assert {:error, {:live_redirect, %{to: "/"}}} =
             live(log_in_user(conn, yuki), ~p"/notebook/settings/files")
  end

  test "an admin moves the files to a bucket, and copies those of before", %{
    conn: conn,
    admin: admin,
    bucket: bucket
  } do
    key = local_file("Fold the steel twelve times.")
    {:ok, view, html} = live(log_in_user(conn, admin), ~p"/notebook/settings/files")
    assert html =~ "Where files are kept"
    assert html =~ "New files are kept on this server"
    assert has_element?(view, ".storage-disk .storage-bar")
    refute has_element?(view, "#storage-copy")

    view |> form("#storage-form", storage: %{kind: "bucket"}) |> render_change()
    assert has_element?(view, ".storage-bucket")
    refute has_element?(view, "#storage_endpoint")

    # Another store than Amazon's asks for its endpoint, and gives its region.
    view |> form("#storage-form", storage: %{kind: "bucket", provider: "r2"}) |> render_change()
    assert has_element?(view, "#storage_endpoint[placeholder*='r2.cloudflarestorage.com']")
    assert has_element?(view, "#storage_region[value=auto]")

    view
    |> form("#storage-form", storage: %{kind: "bucket", provider: "other"})
    |> render_change()

    view
    |> form("#storage-form",
      storage: %{
        kind: "bucket",
        provider: "other",
        endpoint: bucket.endpoint,
        bucket: "notebook-files",
        region: "us-east-1",
        access_key_id: "hanzo",
        secret_access_key: "no-more-swords"
      }
    )
    |> render_submit()

    assert render(view) =~ "New files go to the bucket notebook-files now."
    assert has_element?(view, ".storage-now", "New files go to the bucket notebook-files")
    assert has_element?(view, "#storage-copy", "Files from before are still on this server")

    view |> element("#storage-copy-start") |> render_click()
    assert has_element?(view, ".storage-progress", "Counting the files")
    assert [%{args: args}] = all_enqueued(worker: Storage.Transfer)
    assert :ok = perform_job(Storage.Transfer, args)
    assert key in FakeS3.keys(bucket)
    assert has_element?(view, "#storage-prune")

    view |> element("#storage-prune") |> render_click()
    assert has_element?(view, "#storage-stop")
    run = Storage.transfer()["run"]
    [%{args: args}] = all_enqueued(worker: Storage.Transfer, args: %{"run" => run})
    assert :ok = perform_job(Storage.Transfer, args)
    assert has_element?(view, "#storage-moved", "1 file removed from this server")
    refute has_element?(view, "#storage-copy")
  end

  test "a file is served from the store that has it, to those who may read it", %{
    conn: conn,
    admin: admin,
    bucket: bucket
  } do
    key = local_file("Fold the steel twelve times.")
    signed_in = log_in_user(conn, admin)
    assert get(signed_in, "/uploads/kotoba/" <> key).resp_body == "Fold the steel twelve times."

    {:ok, _config} =
      Storage.save(Scope.for_user(admin), %{
        "kind" => "bucket",
        "provider" => "other",
        "endpoint" => bucket.endpoint,
        "bucket" => "notebook-files",
        "region" => "us-east-1",
        "access_key_id" => "hanzo",
        "secret_access_key" => "no-more-swords"
      })

    scope = Scope.for_user(admin)

    for action <- ["copy", "remove"] do
      {:ok, transfer} = Storage.start_transfer(scope, action)
      :ok = perform_job(Storage.Transfer, %{"run" => transfer["run"], "after" => nil})
    end

    # On the bucket only now, at the same address.
    response = get(log_in_user(build_conn(), admin), "/uploads/kotoba/" <> key)
    assert response.status == 200
    assert response.resp_body == "Fold the steel twelve times."
    assert get(build_conn(), "/uploads/kotoba/" <> key).status == 404
  end

  test "an admin configures OpenID Connect and password sign-in on people settings", %{
    conn: conn,
    admin: admin
  } do
    Req.Test.stub(Notebook.OIDC, fn conn ->
      Req.Test.json(conn, %{
        "issuer" => "https://auth.example.com",
        "authorization_endpoint" => "https://auth.example.com/oauth/authorize",
        "token_endpoint" => "https://auth.example.com/oauth/token",
        "jwks_uri" => "https://auth.example.com/oauth/jwks"
      })
    end)

    {:ok, view, html} = live(log_in_user(conn, admin), ~p"/notebook/settings/people")
    assert html =~ "Single sign-on (OpenID Connect)"
    assert has_element?(view, "#oidc")
    assert has_element?(view, "#password-sign-in")
    refute has_element?(view, "#oidc_issuer")

    # Toggle to OpenID Connect
    view |> form("#oidc-form", oidc: %{enabled: "true"}) |> render_change()
    assert has_element?(view, "#oidc_issuer")
    assert has_element?(view, "#oidc_client_id")
    assert has_element?(view, "#oidc-callback-url[value$='/users/auth/oidc/callback']")

    # Save OIDC configuration
    view
    |> form("#oidc-form",
      oidc: %{
        enabled: "true",
        name: "Google Workspace",
        issuer: "https://auth.example.com",
        client_id: "google-client-id",
        client_secret: "google-secret",
        allowed_domains: "company.com",
        auto_register: "true"
      }
    )
    |> render_submit()

    assert Notebook.OIDC.config().enabled == true
    assert Notebook.OIDC.config().name == "Google Workspace"
    assert Notebook.OIDC.config().allowed_domains == "company.com"

    # Disabling password login is blocked before admin links their own SSO identity
    html =
      view
      |> form("#password-login-form", %{password_login: "disabled"})
      |> render_change()

    assert html =~ "Link your own account"
    assert Notebook.Accounts.password_login?() == true

    # Once admin links an OIDC identity, disabling password login succeeds
    {:ok, _} =
      %UserIdentity{user_id: admin.id}
      |> UserIdentity.changeset(%{
        provider: "oidc",
        issuer: "https://auth.example.com",
        uid: "admin-sub-1",
        email: admin.email
      })
      |> Repo.insert()

    view
    |> form("#password-login-form", %{password_login: "disabled"})
    |> render_change()

    assert Notebook.Accounts.password_login?() == false
  end
end
