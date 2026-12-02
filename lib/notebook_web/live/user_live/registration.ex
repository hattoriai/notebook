defmodule NotebookWeb.UserLive.Registration do
  use NotebookWeb, :live_view
  alias Notebook.{Accounts, Invitations}
  alias Notebook.Accounts.{Providers, User}

  @impl true
  def mount(_params, _session, %{assigns: %{current_scope: %{user: user}}} = socket)
      when not is_nil(user), do: {:ok, redirect(socket, to: ~p"/")}

  def mount(params, _session, socket) do
    invite = params["invite"]

    {:ok,
     assign(socket,
       invite: invite,
       open: Invitations.open?(invite),
       password_login: Accounts.password_login?(),
       providers: Providers.enabled(),
       form: to_form(Accounts.change_user_registration(%User{}, %{}, validate_unique: false))
     )}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <main class="auth-page">
      <div class="auth-intro">
        <p class="eyebrow">Your space starts here</p><h1>Make room for<br />your ideas.</h1><p>
          A shared notebook for words, images, files, and people.
        </p>
        <a class="hattori-mark" href="https://hattori.ai/">Hattori AI</a>
      </div>
      <section :if={not @open} id="invite-only" class="auth-panel" aria-labelledby="register-title">
        <p class="eyebrow">Invite only</p><h2 id="register-title">Join with an invitation</h2>
        <div :if={auto_register(@providers) != []} class="mb-4 space-y-2">
          <p class="mb-3">
            People with an account on {Enum.map_join(auto_register(@providers), " or ", & &1.name)} can join directly.
          </p>
          <.link
            :for={provider <- auto_register(@providers)}
            id={"sso-register-auto-#{provider.key}"}
            href={~p"/users/auth/#{provider.key}"}
            class="button button-primary w-full justify-center"
          >
            Join with {provider.name} <span aria-hidden="true">↗</span>
          </.link>
        </div>
        <p :if={auto_register(@providers) == []}>
          People join this notebook with a link from its admins. Ask one of them for an
          invitation, or open the link they sent you again: each link works once, for seven days.
        </p>
        <p>Already here? <.link navigate={~p"/users/log-in"}>Log in</.link></p>
      </section>
      <section :if={@open} class="auth-panel" aria-labelledby="register-title">
        <p class="eyebrow">Join Notebook</p><h2 id="register-title">Create your account</h2>
        <p>Already here? <.link navigate={~p"/users/log-in"}>Log in</.link></p>

        <div :if={@providers != []} class="mb-4 space-y-2">
          <.link
            :for={provider <- @providers}
            id={"sso-register-#{provider.key}"}
            href={auth_path(provider, @invite)}
            class="button button-primary w-full justify-center"
          >
            Join with {provider.name} <span aria-hidden="true">↗</span>
          </.link>
        </div>

        <p :if={@providers != [] and @password_login} class="text-xs text-center my-4 opacity-60">
          or create a password
        </p>

        <.form
          :if={@password_login}
          for={@form}
          id="registration_form"
          action={~p"/users/register"}
          phx-change="validate"
        >
          <input :if={@invite} type="hidden" name="invite" value={@invite} />
          <.input field={@form[:name]} type="text" label="Your name" autocomplete="name" required />
          <.input field={@form[:email]} type="email" label="Email" autocomplete="email" required />
          <.input
            field={@form[:password]}
            type="password"
            label="Password"
            autocomplete="new-password"
            minlength="12"
            required
          />
          <button class="button button-primary" type="submit">Create account
          <span aria-hidden="true">↗</span></button>
        </.form>
      </section>
    </main>
    """
  end

  @impl true
  def handle_event("validate", %{"user" => params}, socket) do
    changeset =
      Accounts.change_user_registration(%User{}, params,
        validate_unique: false,
        hash_password: false
      )

    {:noreply, assign(socket, form: to_form(changeset, action: :validate))}
  end

  defp auto_register(providers), do: Enum.filter(providers, & &1.auto_register)

  defp auth_path(%{key: key}, invite) when is_binary(invite) and invite != "",
    do: ~p"/users/auth/#{key}?#{[invite: invite]}"

  defp auth_path(%{key: key}, _invite), do: ~p"/users/auth/#{key}"
end
