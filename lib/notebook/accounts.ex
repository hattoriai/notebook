defmodule Notebook.Accounts do
  @moduledoc """
  The Accounts context.
  """

  import Ecto.Query, warn: false

  alias Notebook.Accounts.{
    ExternalIdentity,
    ExternalPolicy,
    Providers,
    Scope,
    User,
    UserIdentity,
    UserNotifier,
    UserToken
  }

  alias Notebook.Repo
  alias Notebook.Storage.Setting

  @sign_in_setting "sign_in"
  @sign_in_topic "sign_in"

  ## Database getters

  @doc "Every account, by name: the people of the notebook."
  # People, not bots' accounts (Notebook.Bots).
  def list_users, do: Repo.all(from u in User, where: not u.bot, order_by: u.name)

  @doc """
  Gets a user by email.

  ## Examples

      iex> get_user_by_email("foo@example.com")
      %User{}

      iex> get_user_by_email("unknown@example.com")
      nil

  """
  def get_user_by_email(email) when is_binary(email) do
    Repo.get_by(User, email: email)
  end

  @doc """
  Gets a user by email and password.

  ## Examples

      iex> get_user_by_email_and_password("foo@example.com", "correct_password")
      %User{}

      iex> get_user_by_email_and_password("foo@example.com", "invalid_password")
      nil

  """
  def get_user_by_email_and_password(email, password)
      when is_binary(email) and is_binary(password) do
    user = Repo.get_by(User, email: email)
    if User.valid_password?(user, password), do: user
  end

  @doc """
  Gets a single user.

  Raises `Ecto.NoResultsError` if the User does not exist.

  ## Examples

      iex> get_user!(123)
      %User{}

      iex> get_user!(456)
      ** (Ecto.NoResultsError)

  """
  def get_user!(id), do: Repo.get!(User, id)

  ## User registration

  @doc """
  Registers a user: a member of General, with a Private space of its own.

  ## Examples

      iex> register_user(%{field: value})
      {:ok, %User{}}

      iex> register_user(%{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def register_user(attrs) do
    changeset = User.registration_changeset(%User{}, attrs)
    name = Ecto.Changeset.get_field(changeset, :name)

    with {:ok, user} <-
           changeset
           |> Ecto.Changeset.put_change(:handle, Notebook.Publishing.free_handle(name))
           |> Ecto.Changeset.put_change(:admin, not Repo.exists?(User))
           |> Repo.insert() do
      Notebook.Spaces.welcome(user)
    end
  end

  def change_user_registration(user, attrs \\ %{}, opts \\ []) do
    User.registration_changeset(user, attrs, opts)
  end

  def change_user_handle(user, attrs \\ %{}),
    do: user |> User.handle_changeset(attrs) |> not_a_slug()

  @doc "Changes a person's handle: the paths of the pages they publish change with it."
  def update_user_handle(user, attrs), do: user |> change_user_handle(attrs) |> Repo.update()

  # Slugs and handles are one list of names (Notebook.Publishing): a page at
  # the top of the site and a person's index are at the same level.
  defp not_a_slug(changeset) do
    Ecto.Changeset.validate_change(changeset, :handle, fn :handle, handle ->
      if Notebook.Publishing.slug?(handle), do: [handle: "is a page's address"], else: []
    end)
  end

  def change_user_name(user, attrs \\ %{}) do
    user
    |> Ecto.Changeset.cast(attrs, [:name])
    |> Ecto.Changeset.validate_required([:name])
    |> Ecto.Changeset.validate_length(:name, min: 2, max: 60)
  end

  def update_user_name(user, attrs), do: user |> change_user_name(attrs) |> Repo.update()

  ## Settings

  @doc """
  Checks whether the user is in sudo mode.

  The user is in sudo mode when the last authentication was done no further
  than 20 minutes ago. The limit can be given as second argument in minutes.
  """
  def sudo_mode?(user, minutes \\ -20)

  def sudo_mode?(%User{authenticated_at: ts}, minutes) when is_struct(ts, DateTime) do
    DateTime.after?(ts, DateTime.utc_now() |> DateTime.add(minutes, :minute))
  end

  def sudo_mode?(_user, _minutes), do: false

  @doc """
  Returns an `%Ecto.Changeset{}` for changing the user email.

  See `Notebook.Accounts.User.email_changeset/3` for a list of supported options.

  ## Examples

      iex> change_user_email(user)
      %Ecto.Changeset{data: %User{}}

  """
  def change_user_email(user, attrs \\ %{}, opts \\ []) do
    User.email_changeset(user, attrs, opts)
  end

  @doc """
  Updates the user email using the given token.

  If the token matches, the user email is updated and the token is deleted.
  """
  def update_user_email(user, token) do
    context = "change:#{user.email}"

    Repo.transact(fn ->
      with {:ok, query} <- UserToken.verify_change_email_token_query(token, context),
           %UserToken{sent_to: email} <- Repo.one(query),
           {:ok, user} <- Repo.update(User.email_changeset(user, %{email: email})),
           {_count, _result} <-
             Repo.delete_all(from(UserToken, where: [user_id: ^user.id, context: ^context])) do
        {:ok, user}
      else
        _ -> {:error, :transaction_aborted}
      end
    end)
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for changing the user password.

  See `Notebook.Accounts.User.password_changeset/3` for a list of supported options.

  ## Examples

      iex> change_user_password(user)
      %Ecto.Changeset{data: %User{}}

  """
  def change_user_password(user, attrs \\ %{}, opts \\ []) do
    User.password_changeset(user, attrs, opts)
  end

  @doc """
  Updates the user password.

  Returns a tuple with the updated user, as well as a list of expired tokens.

  ## Examples

      iex> update_user_password(user, %{password: ...})
      {:ok, {%User{}, [...]}}

      iex> update_user_password(user, %{password: "too short"})
      {:error, %Ecto.Changeset{}}

  """
  def update_user_password(user, attrs) do
    user
    |> User.password_changeset(attrs)
    |> update_user_and_delete_all_tokens()
  end

  ## Session

  @doc """
  Generates a session token.
  """
  def generate_user_session_token(user) do
    {token, user_token} = UserToken.build_session_token(user)
    Repo.insert!(user_token)
    token
  end

  @doc """
  Gets the user with the given signed token.

  If the token is valid `{user, token_inserted_at}` is returned, otherwise `nil` is returned.
  """
  def get_user_by_session_token(token) do
    {:ok, query} = UserToken.verify_session_token_query(token)
    Repo.one(query)
  end

  @doc """
  Gets the user with the given magic link token.
  """
  def get_user_by_magic_link_token(token) do
    with {:ok, query} <- UserToken.verify_magic_link_token_query(token),
         {user, _token} <- Repo.one(query) do
      user
    else
      _ -> nil
    end
  end

  @doc """
  Logs the user in by magic link.

  There are three cases to consider:

  1. The user has already confirmed their email. They are logged in
     and the magic link is expired.

  2. The user has not confirmed their email and no password is set.
     In this case, the user gets confirmed, logged in, and all tokens -
     including session ones - are expired. In theory, no other tokens
     exist but we delete all of them for best security practices.

  3. The user has not confirmed their email but a password is set.
     This cannot happen in the default implementation but may be the
     source of security pitfalls. See the "Mixing magic link and password registration" section of
     `mix help phx.gen.auth`.
  """
  def login_user_by_magic_link(token) do
    {:ok, query} = UserToken.verify_magic_link_token_query(token)

    case Repo.one(query) do
      # Prevent session fixation attacks by disallowing magic links for unconfirmed users with password
      {%User{confirmed_at: nil, hashed_password: hash}, _token} when not is_nil(hash) ->
        raise """
        magic link log in is not allowed for unconfirmed users with a password set!

        This cannot happen with the default implementation, which indicates that you
        might have adapted the code to a different use case. Please make sure to read the
        "Mixing magic link and password registration" section of `mix help phx.gen.auth`.
        """

      {%User{confirmed_at: nil} = user, _token} ->
        user
        |> User.confirm_changeset()
        |> update_user_and_delete_all_tokens()

      {user, token} ->
        Repo.delete!(token)
        {:ok, {user, []}}

      nil ->
        {:error, :not_found}
    end
  end

  @doc ~S"""
  Delivers the update email instructions to the given user.

  ## Examples

      iex> deliver_user_update_email_instructions(user, current_email, &url(~p"/account/settings/confirm-email/#{&1}"))
      {:ok, %{to: ..., body: ...}}

  """
  def deliver_user_update_email_instructions(%User{} = user, current_email, update_email_url_fun)
      when is_function(update_email_url_fun, 1) do
    {encoded_token, user_token} = UserToken.build_email_token(user, "change:#{current_email}")

    Repo.insert!(user_token)
    UserNotifier.deliver_update_email_instructions(user, update_email_url_fun.(encoded_token))
  end

  @doc """
  Delivers the magic link login instructions to the given user.
  """
  def deliver_login_instructions(%User{} = user, magic_link_url_fun)
      when is_function(magic_link_url_fun, 1) do
    {encoded_token, user_token} = UserToken.build_email_token(user, "login")
    Repo.insert!(user_token)
    UserNotifier.deliver_login_instructions(user, magic_link_url_fun.(encoded_token))
  end

  @doc """
  Deletes the signed token with the given context.
  """
  def delete_user_session_token(token) do
    Repo.delete_all(from(UserToken, where: [token: ^token, context: "session"]))
    :ok
  end

  ## Sign-in policy & external authentication

  @doc "Subscribe to notebook-wide sign-in setting changes."
  def subscribe_sign_in, do: Phoenix.PubSub.subscribe(Notebook.PubSub, @sign_in_topic)

  @doc "Whether `NOTEBOOK_FORCE_PASSWORD_LOGIN` emergency recovery override is active."
  def password_login_forced?, do: env_bool("NOTEBOOK_FORCE_PASSWORD_LOGIN", false)

  @doc """
  Whether people may sign in and register with an email and password.

  Always `true` when `NOTEBOOK_FORCE_PASSWORD_LOGIN=true` is set, when no
  external identity provider is currently enabled, or when no admin has an
  identity on an enabled provider. The last guard covers every way password
  sign-in can be turned off (the settings page or `NOTEBOOK_PASSWORD_LOGIN`),
  so the notebook never ends up with no admin able to sign in.
  """
  def password_login? do
    cond do
      password_login_forced?() -> true
      not Providers.any_enabled?() -> true
      stored_password_login() -> true
      true -> not admin_signs_in_externally?()
    end
  end

  defp admin_signs_in_externally? do
    providers = Providers.enabled_keys()

    Repo.exists?(
      from i in UserIdentity,
        join: u in assoc(i, :user),
        where: u.admin and not u.bot and i.provider in ^providers
    )
  end

  @doc """
  Enables or disables password sign-in across the notebook. Only an admin may.

  Disabling password sign-in requires that the admin saving the change already
  has a linked identity on an enabled external provider, preventing accidental
  lockouts.
  """
  def set_password_login(%Scope{} = scope, enabled?) when is_boolean(enabled?) do
    with true <- Scope.admin?(scope) || {:error, :forbidden},
         :ok <- check_not_locking_out(scope, enabled?) do
      persist_password_login(enabled?, scope.user.id)
      {:ok, password_login?()}
    end
  end

  @doc """
  Re-enables stored password sign-in when all external providers have been
  disabled, so turning a different provider on later does not unexpectedly
  disable passwords.
  """
  def ensure_password_login_when_no_providers(user_id) do
    if not Providers.any_enabled?() and not stored_password_login() do
      persist_password_login(true, user_id)
    end

    :ok
  end

  defp check_not_locking_out(_scope, true), do: :ok

  defp check_not_locking_out(%Scope{user: user}, false) do
    has_enabled_identity? =
      user
      |> get_user_identities()
      |> Enum.any?(&Providers.enabled?(&1.provider))

    if has_enabled_identity?, do: :ok, else: {:error, :would_lock_out}
  end

  defp persist_password_login(enabled?, user_id) do
    value = %{"password_login" => enabled?, "saved_by" => user_id}

    Repo.insert!(%Setting{key: @sign_in_setting, value: value},
      on_conflict: [set: [value: value, updated_at: DateTime.utc_now(:second)]],
      conflict_target: :key
    )

    Phoenix.PubSub.broadcast(Notebook.PubSub, @sign_in_topic, {:sign_in, :saved})
  end

  defp stored_password_login do
    case Repo.get(Setting, @sign_in_setting) do
      %Setting{value: %{"password_login" => val}} when is_boolean(val) ->
        val

      _ ->
        env_bool("NOTEBOOK_PASSWORD_LOGIN", true)
    end
  end

  defp env_bool(name, default) do
    case System.get_env(name) do
      nil -> default
      "" -> default
      val -> String.downcase(val) in ~w(true 1 yes)
    end
  end

  @doc "The external identities linked to this user."
  def get_user_identities(%User{id: id}) do
    Repo.all(from i in UserIdentity, where: i.user_id == ^id, order_by: [desc: i.inserted_at])
  end

  @doc "Finds a human user by external identity."
  def get_user_by_identity(%ExternalIdentity{provider: provider, issuer: issuer, uid: uid}) do
    get_user_by_identity(provider, issuer, uid)
  end

  @doc "Finds a human user by external identity provider, issuer (or nil), and subject id."
  def get_user_by_identity(provider, issuer, uid) do
    issuer_query(provider, issuer, uid)
    |> join(:inner, [i], u in assoc(i, :user))
    |> where([_i, u], not u.bot)
    |> select([_i, u], u)
    |> Repo.one()
  end

  defp issuer_query(provider, nil, uid) do
    from(i in UserIdentity,
      where: i.provider == ^provider and is_nil(i.issuer) and i.uid == ^uid
    )
  end

  defp issuer_query(provider, issuer, uid) do
    from(i in UserIdentity,
      where: i.provider == ^provider and i.issuer == ^issuer and i.uid == ^uid
    )
  end

  @doc """
  Resolves a human user from a verified `ExternalIdentity` and provider `ExternalPolicy`:

    1. Validates email presence, verification, and `policy.allowed_domains`.
    2. If already linked by `(provider, issuer, uid)`, updates stored email and returns the user.
    3. If `policy.link_by_email` is `true` and an existing human user matches the email, links
       the identity and returns the user.
    4. Otherwise, if `policy.auto_register` or a valid invitation allows registration, provisions
       the user via `User.external_registration_changeset/2`, links the identity, and welcomes
       them to their spaces.
  """
  @spec resolve_external_user(ExternalIdentity.t(), ExternalPolicy.t(), keyword()) ::
          {:ok, User.t()} | {:error, atom() | Ecto.Changeset.t()}
  def resolve_external_user(
        %ExternalIdentity{} = identity,
        %ExternalPolicy{} = policy,
        opts \\ []
      ) do
    with :ok <- validate_external_email(identity, policy) do
      find_or_provision_external_user(identity, policy, opts)
    end
  end

  defp validate_external_email(%ExternalIdentity{} = identity, %ExternalPolicy{} = policy) do
    cond do
      not is_binary(identity.email) or identity.email == "" -> {:error, :missing_email}
      not identity.email_verified -> {:error, :unverified_email}
      not ExternalPolicy.domain_allowed?(policy, identity.email) -> {:error, :domain_not_allowed}
      true -> :ok
    end
  end

  defp find_or_provision_external_user(identity, policy, opts) do
    cond do
      user = get_user_by_identity(identity) ->
        update_identity_email(identity)
        {:ok, user}

      policy.link_by_email ->
        link_or_provision_by_email(identity, policy, opts)

      true ->
        provision_external_user(identity, policy, opts)
    end
  end

  defp link_or_provision_by_email(identity, policy, opts) do
    case find_human_by_email(identity.email) do
      %User{} = user -> link_external_identity(user, identity)
      nil -> provision_external_user(identity, policy, opts)
    end
  end

  defp update_identity_email(%ExternalIdentity{
         provider: provider,
         issuer: issuer,
         uid: uid,
         email: email
       }) do
    issuer_query(provider, issuer, uid)
    |> Repo.update_all(set: [email: email, updated_at: DateTime.utc_now(:second)])
  end

  defp find_human_by_email(email) do
    Repo.one(from u in User, where: u.email == ^String.downcase(email) and not u.bot)
  end

  defp link_external_identity(user, %ExternalIdentity{} = identity) do
    Repo.transact(fn ->
      changeset =
        %UserIdentity{user_id: user.id}
        |> UserIdentity.changeset(Map.from_struct(identity))

      with {:ok, _linked} <- Repo.insert(changeset) do
        {:ok, maybe_confirm_user(user)}
      end
    end)
  end

  defp maybe_confirm_user(%User{confirmed_at: nil} = user) do
    Repo.update!(User.confirm_changeset(user))
  end

  defp maybe_confirm_user(user), do: user

  defp provision_external_user(identity, policy, opts) do
    invite_token = opts[:invite]

    if policy.auto_register or Notebook.Invitations.open?(invite_token) do
      insert_external_user(identity, invite_token)
    else
      {:error, :invite_only}
    end
  end

  defp insert_external_user(%ExternalIdentity{} = identity, invite_token) do
    name = derive_external_name(identity.name, identity.email)
    now = DateTime.utc_now(:second)

    Repo.transact(fn ->
      admin? = not Repo.exists?(from u in User, where: not u.bot)
      handle = Notebook.Publishing.free_handle(name)

      user_changeset =
        %User{admin: admin?, handle: handle, confirmed_at: now}
        |> User.external_registration_changeset(%{name: name, email: identity.email})

      with {:ok, user} <- Repo.insert(user_changeset),
           {:ok, _linked} <- insert_user_identity(user, identity) do
        maybe_consume_invite(invite_token, user)
        Notebook.Spaces.welcome(user)
      end
    end)
  end

  defp insert_user_identity(user, %ExternalIdentity{} = identity) do
    %UserIdentity{user_id: user.id}
    |> UserIdentity.changeset(Map.from_struct(identity))
    |> Repo.insert()
  end

  defp derive_external_name(raw_name, email) do
    fallback = hd(String.split(email, "@"))

    candidate =
      if is_binary(raw_name) and String.trim(raw_name) != "", do: raw_name, else: fallback

    trimmed = candidate |> String.trim() |> String.slice(0, 60)
    if String.length(trimmed) >= 2, do: trimmed, else: "User"
  end

  defp maybe_consume_invite(invite_token, user)
       when is_binary(invite_token) and invite_token != "" do
    Notebook.Invitations.consume(invite_token, user)
  end

  defp maybe_consume_invite(_invite_token, _user), do: :ok

  ## Token helper

  defp update_user_and_delete_all_tokens(changeset) do
    Repo.transact(fn ->
      with {:ok, user} <- Repo.update(changeset) do
        tokens_to_expire = Repo.all_by(UserToken, user_id: user.id)

        Repo.delete_all(from(t in UserToken, where: t.id in ^Enum.map(tokens_to_expire, & &1.id)))

        {:ok, {user, tokens_to_expire}}
      end
    end)
  end
end
