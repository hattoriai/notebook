defmodule NotebookWeb.AdminLive do
  @moduledoc """
  The notebook's own settings, for its admins: who may join
  (`Notebook.Invitations`), anyone or only with an invitation; where its
  files are kept (`Notebook.Storage`), on this server or in a bucket, and
  the copy of the files from one to the other.
  """
  use NotebookWeb, :live_view

  alias Notebook.{Accounts, Invitations, Publishing, Storage}
  alias Notebook.Accounts.Scope
  alias Notebook.Storage.Usage

  @impl true
  def mount(_params, _session, socket) do
    if Scope.admin?(socket.assigns.current_scope) do
      if connected?(socket) do
        Storage.subscribe()
        Notebook.OIDC.subscribe()
        Accounts.subscribe_sign_in()
      end

      config = Storage.config()

      {:ok,
       socket
       |> assign(page_title: title(socket.assigns.live_action), config: config, samples: [])
       |> assign_form(Storage.change(config))
       |> assign_joining()
       |> assign(publishing_form: to_form(Publishing.change_settings(), as: :publishing))
       |> assign(site: Publishing.config())
       # The site's icon and picture: stored as soon as they are chosen.
       |> allow_upload(:site_icon,
         accept: ~w(.png .jpg .jpeg .webp .gif),
         max_entries: 1,
         max_file_size: 5_000_000,
         auto_upload: true,
         progress: &site_image_progress/3
       )
       |> allow_upload(:site_image,
         accept: ~w(.png .jpg .jpeg .webp .gif),
         max_entries: 1,
         max_file_size: 5_000_000,
         auto_upload: true,
         progress: &site_image_progress/3
       )
       |> assign_other()
       |> assign_usage()}
    else
      {:ok,
       socket
       |> put_flash(:error, "Only the notebook's admins change its settings.")
       |> push_navigate(to: ~p"/")}
    end
  end

  defp title(:people), do: "People · Notebook settings"
  defp title(:agents), do: "Agents · Notebook settings"
  defp title(:files), do: "Files · Notebook settings"
  defp title(:publishing), do: "Publishing · Notebook settings"

  defp assign_form(socket, changeset) do
    assign(socket,
      form: to_form(changeset, as: :storage),
      kind: Ecto.Changeset.get_field(changeset, :kind),
      provider: provider(Ecto.Changeset.get_field(changeset, :provider))
    )
  end

  defp assign_joining(socket) do
    oidc_config = Notebook.OIDC.config()
    oidc_changeset = Notebook.OIDC.change(oidc_config)
    oidc_callback_url = url(~p"/users/auth/oidc/callback")

    socket
    |> assign(mcp_oauth: Notebook.Agents.oauth?())
    |> assign(
      invite_only: Invitations.invite_only?(),
      invitations: Invitations.pending(),
      invite_url: socket.assigns[:invite_url],
      password_login: Accounts.password_login?(),
      password_login_forced: Accounts.password_login_forced?(),
      oidc_config: oidc_config,
      oidc_form: to_form(oidc_changeset, as: :oidc),
      oidc_enabled: Ecto.Changeset.get_field(oidc_changeset, :enabled),
      oidc_callback_url: oidc_callback_url
    )
  end

  defp assign_other(socket) do
    other = if Storage.other_files?(), do: Storage.other()
    assign(socket, other: other, transfer: Storage.transfer())
  end

  # The disk and the database at once; the files counted after, as there
  # may be many.
  defp assign_usage(socket) do
    stores = Enum.reject([Storehouse.Local, Storage.adapter(), socket.assigns.other], &is_nil/1)

    socket
    |> assign(disk: Usage.disk(Usage.root()), database: Usage.database(), files: %{})
    |> start_async(:files, fn -> Map.new(Enum.uniq(stores), &{&1, Usage.files(&1)}) end)
  end

  defp provider(id), do: Enum.find(Storage.providers(), &(&1.id == id)) || hd(Storage.providers())

  @impl true
  def handle_event("publishing_validate", %{"publishing" => params}, socket) do
    changeset = params |> Publishing.change_settings() |> Map.put(:action, :validate)
    {:noreply, assign(socket, publishing_form: to_form(changeset, as: :publishing))}
  end

  def handle_event("site_image_upload", _params, socket), do: {:noreply, socket}

  def handle_event("site_image_remove", %{"kind" => kind}, socket) when kind in ~w(icon image) do
    case Publishing.remove_site_image(socket.assigns.current_scope, String.to_existing_atom(kind)) do
      {:ok, config} ->
        {:noreply, assign(socket, site: config)}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Only the notebook's admins change this.")}
    end
  end

  def handle_event("publishing_save", %{"publishing" => params}, socket) do
    case Publishing.save_settings(socket.assigns.current_scope, params) do
      {:ok, config} ->
        {:noreply,
         socket
         |> assign(publishing_form: to_form(Publishing.change_settings(), as: :publishing))
         |> assign(site: config)
         |> put_flash(:info, "Published pages are read at #{config.url}#{config.prefix} now.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, publishing_form: to_form(changeset, as: :publishing))}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "Only the notebook's admins change its settings.")}
    end
  end

  def handle_event("validate", %{"storage" => params}, socket) do
    params = fill_region(params, socket.assigns.provider)
    changeset = socket.assigns.config |> Storage.change(params) |> Map.put(:action, :validate)
    {:noreply, assign_form(socket, changeset)}
  end

  def handle_event("save", %{"storage" => params}, socket) do
    case Storage.save(socket.assigns.current_scope, params) do
      {:ok, config} ->
        {:noreply,
         socket
         |> assign(config: config)
         |> assign_form(Storage.change(config))
         |> assign_other()
         |> assign_usage()
         |> put_flash(:info, saved(config))}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign_form(socket, changeset)}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "Only the notebook's admins change its settings.")}
    end
  end

  def handle_event("joining", %{"joining" => joining}, socket)
      when joining in ["open", "invite"] do
    case Invitations.set_invite_only(socket.assigns.current_scope, joining == "invite") do
      {:ok, true} ->
        {:noreply,
         socket |> assign_joining() |> put_flash(:info, "People join with an invitation now.")}

      {:ok, false} ->
        {:noreply, socket |> assign_joining() |> put_flash(:info, "Anyone may join now.")}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "Only the notebook's admins change its settings.")}
    end
  end

  def handle_event("connecting", %{"connecting" => connecting}, socket)
      when connecting in ["token", "oauth"] do
    case Notebook.Agents.set_oauth(socket.assigns.current_scope, connecting == "oauth") do
      {:ok, true} ->
        {:noreply,
         socket
         |> assign_joining()
         |> put_flash(:info, "MCP clients may sign in with OAuth now, as well as with tokens.")}

      {:ok, false} ->
        {:noreply,
         socket
         |> assign_joining()
         |> put_flash(:info, "MCP clients connect with tokens only now.")}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "Only the notebook's admins change its settings.")}
    end
  end

  def handle_event("invite", _params, socket) do
    case Invitations.create(socket.assigns.current_scope) do
      {:ok, _invitation, token} ->
        url = url(~p"/users/register?#{[invite: token]}")
        {:noreply, socket |> assign(invite_url: url) |> assign_joining()}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "Only the notebook's admins invite people.")}
    end
  end

  def handle_event("revoke", %{"id" => id}, socket) do
    case Invitations.revoke(socket.assigns.current_scope, String.to_integer(id)) do
      {:ok, _invitation} -> {:noreply, socket |> assign(invite_url: nil) |> assign_joining()}
      {:error, _reason} -> {:noreply, assign_joining(socket)}
    end
  end

  def handle_event("password_login", %{"password_login" => mode}, socket)
      when mode in ["enabled", "disabled"] do
    case Accounts.set_password_login(socket.assigns.current_scope, mode == "enabled") do
      {:ok, true} ->
        {:noreply,
         socket
         |> assign_joining()
         |> put_flash(:info, "Email and password sign-in is enabled.")}

      {:ok, false} ->
        {:noreply,
         socket
         |> assign_joining()
         |> put_flash(:info, "People sign in with Single Sign-On only now.")}

      {:error, :would_lock_out} ->
        {:noreply,
         socket
         |> assign_joining()
         |> put_flash(
           :error,
           "Link your own account to an enabled Single Sign-On provider before turning off password sign-in."
         )}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "Only the notebook's admins change its settings.")}
    end
  end

  def handle_event("oidc_validate", %{"oidc" => params}, socket) do
    changeset =
      socket.assigns.oidc_config
      |> Notebook.OIDC.change(params)
      |> Map.put(:action, :validate)

    {:noreply,
     assign(socket,
       oidc_form: to_form(changeset, as: :oidc),
       oidc_enabled: Ecto.Changeset.get_field(changeset, :enabled)
     )}
  end

  def handle_event("oidc_save", %{"oidc" => params}, socket) do
    case Notebook.OIDC.save(socket.assigns.current_scope, params) do
      {:ok, _config} ->
        {:noreply,
         socket
         |> assign_joining()
         |> put_flash(:info, "Single sign-on settings saved.")}

      {:error, changeset} ->
        {:noreply, assign(socket, oidc_form: to_form(changeset, as: :oidc))}
    end
  end

  def handle_event("transfer", %{"action" => action}, socket) when action in ["copy", "remove"] do
    case Storage.start_transfer(socket.assigns.current_scope, action) do
      {:ok, transfer} -> {:noreply, assign(socket, transfer: transfer, samples: [])}
      {:error, :busy} -> {:noreply, put_flash(socket, :error, "Files are moving already.")}
      {:error, _reason} -> {:noreply, put_flash(socket, :error, "There are no files to move.")}
    end
  end

  def handle_event("stop", _params, socket) do
    case Storage.stop_transfer(socket.assigns.current_scope) do
      {:ok, transfer} -> {:noreply, assign(socket, transfer: transfer)}
      {:error, _reason} -> {:noreply, socket}
    end
  end

  def handle_event("resume", _params, socket) do
    case Storage.resume_transfer(socket.assigns.current_scope) do
      {:ok, transfer} -> {:noreply, assign(socket, transfer: transfer, samples: [])}
      {:error, _reason} -> {:noreply, socket}
    end
  end

  @impl true
  def handle_async(:files, {:ok, files}, socket), do: {:noreply, assign(socket, files: files)}
  def handle_async(:files, {:exit, _reason}, socket), do: {:noreply, socket}

  @impl true
  def handle_info({:storage, :transfer, %{"state" => state} = transfer}, socket)
      when state in ["counting", "running"] do
    {:noreply,
     assign(socket, transfer: transfer, samples: sample(socket.assigns.samples, transfer))}
  end

  # Done or stopped: what is where now.
  def handle_info({:storage, :transfer, transfer}, socket) do
    {:noreply,
     socket
     |> assign_other()
     |> assign(transfer: transfer, samples: [])
     |> assign_usage()}
  end

  def handle_info({:storage, :saved}, socket) do
    config = Storage.config()
    {:noreply, socket |> assign(config: config) |> assign_other()}
  end

  def handle_info({:oidc, :saved}, socket) do
    {:noreply, assign_joining(socket)}
  end

  def handle_info({:sign_in, :saved}, socket) do
    {:noreply, assign_joining(socket)}
  end

  # The bytes done, at most a minute back: how fast they go now.
  defp sample(samples, %{"done_bytes" => bytes}) do
    now = System.monotonic_time(:millisecond)
    Enum.take_while([{now, bytes} | samples], fn {at, _bytes} -> now - at < 60_000 end)
  end

  defp rate([{t1, b1} | _rest] = samples) when length(samples) > 1 do
    {t0, b0} = List.last(samples)
    if t1 > t0, do: (b1 - b0) * 1000 / (t1 - t0)
  end

  defp rate(_samples), do: nil

  # A store chosen with no region yet: its own.
  defp fill_region(%{"provider" => id} = params, previous) do
    region = params["region"] || ""

    if id != previous.id and (region == "" or region == previous.region),
      do: Map.put(params, "region", provider(id).region),
      else: params
  end

  defp fill_region(params, _previous), do: params

  defp saved(%{kind: "bucket", bucket: bucket}),
    do: "New files go to the bucket #{bucket} now."

  defp saved(_config), do: "New files are kept on this server now."

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.settings
      area={:notebook}
      current={@live_action}
      flash={@flash}
      jumon={@jumon}
      class="admin-page"
    >
      <div class="settings-grid">
        <section :if={@live_action == :people} class="settings-wide" id="joining">
          <h2>Who joins</h2>
          <p>
            Anyone may create an account, or only people an admin invites. An invitation is a
            link: it works once, for seven days. Send it as you like.
          </p>

          <form id="joining-form" class="settings-form" phx-change="joining">
            <fieldset class="storage-kinds">
              <legend>Who may create an account</legend>
              <label class={["storage-kind", not @invite_only && "is-chosen"]}>
                <input type="radio" name="joining" value="open" checked={not @invite_only} />
                <.icon name="hero-globe-alt" class="size-5" />
                <span><strong>Anyone</strong><small>The Register page is open to all.</small></span>
              </label>
              <label class={["storage-kind", @invite_only && "is-chosen"]}>
                <input type="radio" name="joining" value="invite" checked={@invite_only} />
                <.icon name="hero-envelope" class="size-5" />
                <span>
                  <strong>Invite only</strong><small>People join with a link from an admin.</small>
                </span>
              </label>
            </fieldset>
          </form>

          <div :if={@invite_only} id="invitations" class="invitations">
            <button id="invite-button" type="button" class="button" phx-click="invite">
              Make an invitation link
            </button>
            <div :if={@invite_url} class="share-url">
              <input
                data-1p-ignore
                id="invite-url"
                type="text"
                value={@invite_url}
                readonly
                aria-label="The link"
              />
              <button
                type="button"
                class="button"
                phx-click={JS.dispatch("notebook:copy", to: "#invite-url")}
              >
                Copy
              </button>
              <p>Copy it now: it shows once.</p>
            </div>
            <ul :if={@invitations != []} class="invitation-list">
              <li :for={invitation <- @invitations} id={"invitation-#{invitation.id}"}>
                <span>
                  Made {Calendar.strftime(invitation.inserted_at, "%-d %B")}{if invitation.invited_by,
                    do: " by #{invitation.invited_by.name}"} · expires {Calendar.strftime(
                    invitation.expires_at,
                    "%-d %B"
                  )}
                </span>
                <button
                  type="button"
                  class="copy-action"
                  phx-click="revoke"
                  phx-value-id={invitation.id}
                >
                  Take back
                </button>
              </li>
            </ul>
          </div>
        </section>

        <section :if={@live_action == :people} class="settings-wide" id="oidc">
          <h2>Single sign-on (OpenID Connect)</h2>
          <p>
            Let people sign in with your team's identity provider: Google Workspace, Okta,
            Keycloak, Microsoft Entra ID, Authentik, or any service supporting OpenID Connect Discovery.
          </p>

          <.form
            for={@oidc_form}
            id="oidc-form"
            class="settings-form"
            phx-change="oidc_validate"
            phx-submit="oidc_save"
          >
            <fieldset class="storage-kinds">
              <legend>OpenID Connect</legend>
              <label class={["storage-kind", not @oidc_enabled && "is-chosen"]}>
                <input
                  type="radio"
                  name={@oidc_form[:enabled].name}
                  value="false"
                  checked={not @oidc_enabled}
                />
                <.icon name="hero-no-symbol" class="size-5" />
                <span>
                  <strong>Off</strong><small>OpenID Connect is not offered on the sign-in page.</small>
                </span>
              </label>
              <label class={["storage-kind", @oidc_enabled && "is-chosen"]}>
                <input
                  type="radio"
                  name={@oidc_form[:enabled].name}
                  value="true"
                  checked={@oidc_enabled}
                />
                <.icon name="hero-shield-check" class="size-5" />
                <span>
                  <strong>OpenID Connect</strong><small>Sign in with your organization's provider.</small>
                </span>
              </label>
            </fieldset>

            <div :if={@oidc_enabled} class="storage-bucket">
              <div class="storage-pair">
                <.input
                  field={@oidc_form[:name]}
                  type="text"
                  label="Provider name"
                  placeholder="Single Sign-On (e.g. Google, Okta)"
                />
                <.input
                  field={@oidc_form[:issuer]}
                  type="url"
                  label="Issuer URL (Discovery)"
                  placeholder="https://accounts.google.com"
                  autocomplete="off"
                />
              </div>

              <div class="storage-pair">
                <.input
                  field={@oidc_form[:client_id]}
                  type="text"
                  label="Client ID"
                  autocomplete="off"
                />
                <.input
                  field={@oidc_form[:client_secret]}
                  type="password"
                  label="Client Secret"
                  value=""
                  placeholder={
                    if @oidc_config.secret?, do: "Kept. Type a new one to change it", else: ""
                  }
                  autocomplete="new-password"
                />
              </div>

              <div>
                <label class="label mb-1">Callback URL (Redirect URI)</label>
                <div class="share-url">
                  <input
                    data-1p-ignore
                    id="oidc-callback-url"
                    type="text"
                    value={@oidc_callback_url}
                    readonly
                    aria-label="The Callback URL"
                  />
                  <.copy_button
                    id="copy-oidc-callback"
                    text={@oidc_callback_url}
                    what="Callback URL"
                    class="button"
                  >
                    Copy
                  </.copy_button>
                </div>
                <p class="field-hint">
                  Register this address in your identity provider's client settings.
                </p>
              </div>

              <.input
                field={@oidc_form[:allowed_domains]}
                type="text"
                label="Allowed email domains"
                placeholder="example.com, mycompany.org (leave blank to allow any domain)"
              />

              <div class="storage-serve">
                <.input
                  field={@oidc_form[:auto_register]}
                  type="checkbox"
                  label="Allow new accounts without an invitation link"
                />
              </div>
            </div>

            <button
              class="button button-primary"
              type="submit"
              phx-disable-with="Checking provider…"
            >
              {if @oidc_enabled, do: "Check and save", else: "Save"}
            </button>
          </.form>
        </section>

        <section :if={@live_action == :people} class="settings-wide" id="password-sign-in">
          <h2>Password sign-in</h2>
          <p>
            Whether people may sign in and register with an email and password, or only through an
            enabled Single Sign-On provider. Your own admin account must be linked to an enabled
            provider before password sign-in can be turned off.
          </p>

          <form id="password-login-form" class="settings-form" phx-change="password_login">
            <fieldset class="storage-kinds">
              <legend>Email and password</legend>
              <label class={["storage-kind", @password_login && "is-chosen"]}>
                <input
                  type="radio"
                  name="password_login"
                  value="enabled"
                  checked={@password_login}
                />
                <.icon name="hero-key" class="size-5" />
                <span>
                  <strong>Allowed</strong><small>People may sign in with an email and password.</small>
                </span>
              </label>
              <label class={["storage-kind", not @password_login && "is-chosen"]}>
                <input
                  type="radio"
                  name="password_login"
                  value="disabled"
                  checked={not @password_login}
                />
                <.icon name="hero-lock-closed" class="size-5" />
                <span>
                  <strong>Single Sign-On only</strong><small>Password sign-in and registration are disabled.</small>
                </span>
              </label>
            </fieldset>
            <p :if={@password_login_forced} class="field-hint">
              Password sign-in is currently forced on by <code>NOTEBOOK_FORCE_PASSWORD_LOGIN</code>.
            </p>
          </form>
        </section>

        <section :if={@live_action == :agents} class="settings-wide" id="connecting">
          <h2>How agents connect</h2>
          <p>
            Claude Code, Codex and other MCP clients connect with an agent's token, from each
            person's Agents page. With OAuth too, a person can sign in to the Notebook from their
            client instead, and act as any of their agents, switching between them as they work.
            Admins can also act as the notebook's bots.
          </p>

          <form id="connecting-form" class="settings-form" phx-change="connecting">
            <fieldset class="storage-kinds">
              <legend>MCP clients connect with</legend>
              <label class={["storage-kind", not @mcp_oauth && "is-chosen"]}>
                <input type="radio" name="connecting" value="token" checked={not @mcp_oauth} />
                <.icon name="hero-key" class="size-5" />
                <span>
                  <strong>Tokens</strong><small>An agent's token, made on the Agents page.</small>
                </span>
              </label>
              <label class={["storage-kind", @mcp_oauth && "is-chosen"]}>
                <input type="radio" name="connecting" value="oauth" checked={@mcp_oauth} />
                <.icon name="hero-arrow-right-end-on-rectangle" class="size-5" />
                <span>
                  <strong>Tokens and OAuth</strong><small>Or sign in from the client, and act as any of your agents.</small>
                </span>
              </label>
            </fieldset>
          </form>
        </section>

        <section :if={@live_action == :publishing} class="settings-wide" id="publishing">
          <h2>Where published pages are read</h2>
          <p>
            A page or a folder published is for anyone to read, at an address of the
            notebook's own. It can also be read at a site of yours, beside its own pages, through
            that site's proxy: see <a
              href="https://github.com/hattoriai/notebook/blob/main/guides/publishing.md"
              target="_blank"
              rel="noopener"
            >Publishing</a>.
          </p>

          <.form
            for={@publishing_form}
            id="publishing-form"
            class="settings-form"
            phx-change="publishing_validate"
            phx-submit="publishing_save"
          >
            <.input
              field={@publishing_form[:url]}
              type="text"
              label="Its site"
              placeholder={NotebookWeb.Endpoint.url()}
              autocomplete="off"
            />
            <p class="field-hint">Empty, the notebook's own address.</p>
            <.input
              field={@publishing_form[:prefix]}
              type="text"
              label="Under a path"
              placeholder="Nothing: at the top of the site"
              autocomplete="off"
            />
            <.input field={@publishing_form[:name]} type="text" label="The site's name" />
            <.input
              field={@publishing_form[:description]}
              type="textarea"
              label="What the site is, in a line"
              placeholder="For search engines, and the pages that list others"
            />
            <p class="publishing-example" id="publishing-example">
              A page of your Private space is read at <strong>{example(@publishing_form, @current_scope.user.handle)}</strong>; one of a
              team space, under the space's name, such as <strong>{example(@publishing_form, "open-source")}</strong>, or at the top, <strong>{example(@publishing_form, nil)}</strong>, as its admins choose on its page.
            </p>
            <button class="button button-primary" type="submit">Save</button>
          </.form>

          <div class="site-images">
            <.site_image
              kind={:icon}
              title="Its icon"
              hint="The browser tab's, and a phone's home screen. Square: a PNG of 512 × 512 is best."
              url={@site.icon}
              upload={@uploads.site_icon}
            />
            <.site_image
              kind={:image}
              title="The picture of a shared link"
              hint="What Slack, X or Messages show for a page with no image of its own. 1200 × 630."
              url={@site.image}
              upload={@uploads.site_image}
            />
          </div>
        </section>

        <section :if={@live_action == :files} class="settings-wide" id="storage">
          <h2>Where files are kept</h2>
          <p>
            The images and attachments of the pages. Keep them on this server, or in a bucket
            that speaks S3: a server's disk fills up, and on Fly.io or a container it may not last.
            The pages keep their files' addresses wherever the files are.
          </p>

          <.usage config={@config} disk={@disk} database={@database} files={@files} />

          <.form
            for={@form}
            id="storage-form"
            phx-change="validate"
            phx-submit="save"
            class="settings-form storage-form"
          >
            <fieldset class="storage-kinds">
              <legend>Keep new files</legend>
              <label class={["storage-kind", @kind == "local" && "is-chosen"]}>
                <input type="radio" name={@form[:kind].name} value="local" checked={@kind == "local"} />
                <.icon name="hero-server" class="size-5" />
                <span><strong>On this server</strong><small>Its disk, beside the database.</small></span>
              </label>
              <label class={["storage-kind", @kind == "bucket" && "is-chosen"]}>
                <input
                  type="radio"
                  name={@form[:kind].name}
                  value="bucket"
                  checked={@kind == "bucket"}
                />
                <.icon name="hero-cloud" class="size-5" />
                <span>
                  <strong>In a bucket</strong><small>Amazon S3, Cloudflare R2, Tigris, Backblaze B2, MinIO…</small>
                </span>
              </label>
            </fieldset>

            <div :if={@kind == "bucket"} class="storage-bucket">
              <.input
                field={@form[:provider]}
                type="select"
                label="Store"
                options={Enum.map(Storage.providers(), &{&1.name, &1.id})}
              />
              <.input
                :if={@provider.id != "aws"}
                field={@form[:endpoint]}
                type="url"
                label="Endpoint"
                placeholder={@provider.endpoint}
                autocomplete="off"
              />
              <div class="storage-pair">
                <.input field={@form[:bucket]} type="text" label="Bucket" autocomplete="off" />
                <.input
                  field={@form[:region]}
                  type="text"
                  label="Region"
                  placeholder={@provider.region}
                  autocomplete="off"
                />
              </div>
              <div class="storage-pair">
                <.input
                  field={@form[:access_key_id]}
                  type="text"
                  label="Access key ID"
                  autocomplete="off"
                />
                <.input
                  field={@form[:secret_access_key]}
                  type="password"
                  label="Secret access key"
                  value=""
                  placeholder={if @config.secret?, do: "Kept. Type a new one to change it", else: ""}
                  autocomplete="new-password"
                />
              </div>

              <fieldset class="storage-serve">
                <legend>Serve the files</legend>
                <label>
                  <input
                    type="radio"
                    name={@form[:serve].name}
                    value="app"
                    checked={@form[:serve].value != "redirect"}
                  />
                  <span>
                    <strong>Through the notebook</strong>
                    <small>The bucket stays private; each file goes by this server.</small>
                  </span>
                </label>
                <label>
                  <input
                    type="radio"
                    name={@form[:serve].name}
                    value="redirect"
                    checked={@form[:serve].value == "redirect"}
                  />
                  <span>
                    <strong>Straight from the bucket</strong>
                    <small>By links the bucket signs for five minutes: lighter for this server.</small>
                  </span>
                </label>
              </fieldset>

              <p class="storage-hint">
                <.icon name="hero-light-bulb" class="size-4" />
                <span>
                  A Google Drive, Dropbox or OneDrive speaks S3 through <a
                    href="https://rclone.org/commands/rclone_serve_s3/"
                    target="_blank"
                    rel="noopener"
                  >rclone serve s3</a>:
                  give its address as the endpoint.
                </span>
              </p>
            </div>

            <button
              class="button button-primary"
              type="submit"
              phx-disable-with="Checking the bucket…"
            >
              {if @kind == "bucket", do: "Check and save", else: "Save"}
            </button>
          </.form>

          <.transfer other={@other} transfer={@transfer} files={@files} rate={rate(@samples)} />
        </section>
      </div>
    </Layouts.settings>
    """
  end

  attr :config, :any, required: true
  attr :disk, :map, default: nil
  attr :database, :integer, default: 0
  attr :files, :map, default: %{}

  # Where the files are now, and the room they take: this server's disk,
  # as a bar of the notebook's files, its database, the rest and what is
  # free; the bucket's files, counted.
  defp usage(assigns) do
    local = assigns.files[Storehouse.Local]
    disk = assigns.disk
    files = (local && local.bytes) || 0

    # The bar is of the room there is to use: what is used and what is free
    # (a disk keeps some for its system, and a container may see a bigger one).
    room = disk && disk.used + disk.free

    segments =
      if room && room > 0 do
        other = max(disk.used - files - assigns.database, 0)

        for {name, bytes} <- [files: files, database: assigns.database, other: other],
            do: {name, Float.round(bytes * 100 / room, 2)}
      end

    assigns =
      assign(assigns,
        local: local,
        bucket: assigns.files[Storehouse.S3],
        segments: segments,
        full: room && room > 0 && round(disk.used * 100 / room)
      )

    ~H"""
    <div class="storage-usage" id="storage-usage">
      <div class={["storage-now", @config.kind == "bucket" && "is-bucket"]}>
        <.icon
          name={if @config.kind == "bucket", do: "hero-cloud", else: "hero-server"}
          class="size-5"
        />
        <div :if={@config.kind == "bucket"}>
          <strong>New files go to the bucket {@config.bucket}</strong>
          <small>
            {provider(@config.provider).name} · {@config.endpoint ||
              "s3.#{@config.region}.amazonaws.com"}
          </small>
        </div>
        <div :if={@config.kind != "bucket"}>
          <strong>New files are kept on this server</strong>
          <small>{Usage.root()}</small>
        </div>
      </div>

      <div :if={@disk} class="storage-disk">
        <div class="storage-disk-head">
          <strong>This server's disk</strong>
          <span>
            <b>{Usage.human(@disk.free)}</b> free of {Usage.human(@disk.total)}
          </span>
        </div>
        <div
          class={["storage-bar", @full >= 85 && "is-full"]}
          role="img"
          aria-label={"#{@full}% of the disk is used"}
        >
          <span :for={{name, percent} <- @segments} class={"is-#{name}"} style={"width: #{percent}%"}></span>
        </div>
        <ul class="storage-legend">
          <li class="is-files">
            Files here <b>{if @local, do: Usage.human(@local.bytes), else: "counting…"}</b>
            <small :if={@local}>{count(@local.count)}</small>
          </li>
          <li class="is-database">Database <b>{Usage.human(@database)}</b></li>
          <li class="is-other">
            Everything else
            <b>{Usage.human(max(@disk.used - ((@local && @local.bytes) || 0) - @database, 0))}</b>
          </li>
          <li class="is-free">Free <b>{Usage.human(@disk.free)}</b></li>
        </ul>
        <p :if={@full >= 85 and @config.kind != "bucket"} class="storage-warning">
          <.icon name="hero-exclamation-triangle" class="size-4" />
          The disk is {@full}% full. A bucket keeps the files off it.
        </p>
      </div>

      <div :if={@config.kind == "bucket"} class="storage-bucket-usage">
        <.icon name="hero-cloud" class="size-4" />
        <span>
          In the bucket:
          <b>{if @bucket,
            do: "#{Usage.human(@bucket.bytes)} · #{count(@bucket.count)}",
            else: "counting…"}</b>
        </span>
      </div>
    </div>
    """
  end

  attr :other, :any, default: nil
  attr :transfer, :map, default: nil
  attr :files, :map, default: %{}
  attr :rate, :any, default: nil

  # The files of before, and their move to where new files go: a copy,
  # then the originals removed, with its progress as it goes.
  defp transfer(assigns) do
    transfer = assigns.transfer
    active? = transfer && transfer["state"] in ["counting", "running", "stopped"]

    assigns =
      assign(assigns,
        active?: active?,
        percent: percent(transfer),
        left: left(transfer, assigns.rate),
        from: transfer && store(transfer["from"]),
        held: assigns.other && assigns.files[assigns.other]
      )

    ~H"""
    <div :if={@other || @active?} class="storage-copy" id="storage-copy">
      <%= cond do %>
        <% @active? -> %>
          <div class="storage-progress">
            <div class="storage-progress-head">
              <strong>
                {verb(@transfer)} {if @transfer["action"] == "copy",
                  do: "to #{where_to(@from)}",
                  else: "from #{where(@from)}"}
              </strong>
              <span :if={@transfer["total"]}>{@percent}%</span>
            </div>
            <div class={[
              "storage-bar storage-progress-bar",
              @transfer["state"] == "counting" && "is-counting"
            ]}>
              <span class="is-files" style={"width: #{@percent}%"}></span>
            </div>
            <p :if={@transfer["state"] == "counting"}>
              Counting the files{if @transfer["total"],
                do: "… #{count(@transfer["total"])}",
                else: "…"}
            </p>
            <p :if={@transfer["total"]}>
              {number(@transfer["done"])} of {count(@transfer["total"])} · {Usage.human(
                @transfer["done_bytes"]
              )} of {Usage.human(@transfer["total_bytes"])}
              <span :if={@left && @transfer["state"] == "running"}> · {@left}</span>
            </p>
            <p :if={@transfer["failed"] > 0} class="storage-failed">
              {count(@transfer["failed"])} couldn't be moved yet; they are kept where they are.
            </p>
            <p :if={@transfer["state"] != "stopped"} class="storage-progress-note">
              It goes on in the background: leave this page, or restart the notebook, and it carries on.
            </p>
            <p :if={@transfer["state"] == "stopped"} class="storage-progress-note">
              Stopped. It goes on from where it was, and the files already moved stay where they are.
            </p>
          </div>
          <div class="storage-copy-actions">
            <button
              :if={@transfer["state"] != "stopped"}
              type="button"
              class="button"
              phx-click="stop"
              id="storage-stop"
            >
              Stop
            </button>
            <button
              :if={@transfer["state"] == "stopped"}
              type="button"
              class="button button-primary"
              phx-click="resume"
              id="storage-resume"
            >
              Go on
            </button>
          </div>
        <% @transfer && @transfer["action"] == "copy" && @transfer["state"] == "done" && @other -> %>
          <div>
            <strong>Copied. The originals are still {place(@other)}</strong>
            <p class="storage-copied">
              {count(@transfer["moved"])} copied, {number(@transfer["skipped"])} there already<span :if={
                @transfer["failed"] > 0
              }>, {number(@transfer["failed"])} failed</span>.
              Remove the originals to free their room: only those the new store has, the same size, go.
            </p>
            <.errors errors={@transfer["errors"]} />
          </div>
          <div class="storage-copy-actions">
            <button
              type="button"
              class="button"
              phx-click="transfer"
              phx-value-action="copy"
              id="storage-copy-start"
            >
              Copy again
            </button>
            <button
              type="button"
              class="button button-primary"
              phx-click="transfer"
              phx-value-action="remove"
              id="storage-prune"
              data-confirm={"Remove the files #{place(@other)} that the new store has now?"}
            >
              Remove them from {where(@other)}
            </button>
          </div>
        <% true -> %>
          <div>
            <strong>Files from before are still {place(@other)}</strong>
            <p>
              <span :if={@held}>{count(@held.count)}, {Usage.human(@held.bytes)}. </span>
              They are served from there until they are copied. A copy keeps their addresses,
              skips what is there already, and shows how far it is.
            </p>
          </div>
          <div class="storage-copy-actions">
            <button
              type="button"
              class="button button-primary"
              phx-click="transfer"
              phx-value-action="copy"
              id="storage-copy-start"
            >
              Copy them to {where_to(@other)}
            </button>
          </div>
      <% end %>
    </div>
    <p
      :if={
        @transfer && @transfer["action"] == "remove" && @transfer["state"] == "done" && is_nil(@other)
      }
      class="storage-moved"
      id="storage-moved"
    >
      <.icon name="hero-check-circle" class="size-5" />
      All the files are where new files go: {count(@transfer["moved"])} removed from {where(
        store(@transfer["from"])
      )}.
    </p>
    """
  end

  attr :errors, :list, default: []

  defp errors(assigns) do
    ~H"""
    <details :if={@errors != []} class="storage-errors">
      <summary>What failed</summary>
      <ul>
        <li :for={error <- @errors}><code>{error["key"]}</code> {error["reason"]}</li>
      </ul>
    </details>
    """
  end

  defp verb(%{"state" => "stopped", "action" => "copy"}), do: "Copying stopped, on the way"
  defp verb(%{"state" => "stopped"}), do: "Removing stopped, on the way"
  defp verb(%{"action" => "copy"}), do: "Copying the files"
  defp verb(_transfer), do: "Removing the files"

  defp percent(%{"total" => total, "done" => done}) when is_integer(total) and total > 0,
    do: min(floor(done * 100 / total), 100)

  defp percent(%{"total" => 0}), do: 100
  defp percent(_transfer), do: 0

  # The time left, at the rate of the last minute.
  defp left(%{"total_bytes" => total, "done_bytes" => done}, rate)
       when is_integer(total) and is_number(rate) and rate > 0 do
    seconds = round((total - done) / rate)

    cond do
      seconds < 60 -> "less than a minute left"
      seconds < 3600 -> "about #{div(seconds, 60) + 1} minutes left"
      true -> "about #{Float.round(seconds / 3600, 1)} hours left"
    end <> " · #{Usage.human(round(rate))}/s"
  end

  defp left(_transfer, _rate), do: nil

  defp count(1), do: "1 file"
  defp count(n), do: "#{number(n)} files"

  defp number(n) when is_integer(n),
    do:
      n
      |> Integer.to_string()
      |> String.reverse()
      |> String.replace(~r/(\d{3})(?=\d)/, "\\1,")
      |> String.reverse()

  defp number(_n), do: "0"

  defp store("Storehouse.Local"), do: Storehouse.Local
  defp store(_bucket), do: Storehouse.S3

  defp place(Storehouse.Local), do: "on this server"
  defp place(_bucket), do: "in the bucket"

  defp where(Storehouse.Local), do: "this server"
  defp where(_bucket), do: "the bucket"

  # Where the files of `from` go: the other place.
  defp where_to(Storehouse.Local), do: "the bucket"
  defp where_to(_bucket), do: "this server"

  # Where a page published as "kotoba" is read, with the form's values: at
  # the top, or under a handle.
  defp example(form, handle) do
    url = present(form[:url].value) || NotebookWeb.Endpoint.url()
    prefix = form[:prefix].value |> to_string() |> String.trim() |> String.trim("/")

    [url, prefix, handle, "kotoba"]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join("/")
  end

  defp present(value) when is_binary(value),
    do: if(String.trim(value) == "", do: nil, else: String.trim(value))

  defp present(_value), do: nil

  # The site's icon or picture, kept as soon as it is uploaded.
  defp site_image_progress(name, entry, socket) when name in [:site_icon, :site_image] do
    if entry.done? do
      kind = if name == :site_icon, do: :icon, else: :image

      result =
        consume_uploaded_entry(socket, entry, fn %{path: path} ->
          {:ok,
           Publishing.save_site_image(socket.assigns.current_scope, kind, path, entry.client_name)}
        end)

      case result do
        {:ok, config} ->
          {:noreply, assign(socket, site: config)}

        {:error, _reason} ->
          {:noreply,
           put_flash(
             socket,
             :error,
             "That could not be the site's: use a PNG, JPEG, WebP or GIF."
           )}
      end
    else
      {:noreply, socket}
    end
  end

  attr :kind, :atom, required: true
  attr :title, :string, required: true
  attr :hint, :string, required: true
  attr :url, :string, default: nil
  attr :upload, :any, required: true

  # One of the site's images: its preview, and the way to change or remove it.
  defp site_image(assigns) do
    ~H"""
    <div class={["site-image", "site-image-#{@kind}"]} id={"site-#{@kind}"}>
      <div class="site-image-preview">
        <img :if={@url} src={@url} alt="" />
        <.icon :if={is_nil(@url)} name="hero-photo" class="size-6" />
      </div>
      <div class="site-image-text">
        <strong>{@title}</strong>
        <small>{@hint}</small>
        <form id={"site-#{@kind}-form"} phx-change="site_image_upload" class="site-image-actions">
          <label class="copy-action">
            <.live_file_input upload={@upload} class="sr-only" />
            <.icon name="hero-arrow-up-tray" class="size-4" />
            {if @url, do: "Change it", else: "Upload one"}
          </label>
          <button
            :if={@url}
            type="button"
            class="copy-action"
            phx-click="site_image_remove"
            phx-value-kind={@kind}
          >
            Remove
          </button>
        </form>
        <p
          :for={
            error <-
              upload_errors(@upload) ++ Enum.flat_map(@upload.entries, &upload_errors(@upload, &1))
          }
          class="field-error"
        >
          {if error == :too_large, do: "Larger than 5 MB.", else: "Use a PNG, JPEG, WebP or GIF."}
        </p>
      </div>
    </div>
    """
  end
end
