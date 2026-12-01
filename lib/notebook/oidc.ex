defmodule Notebook.OIDC do
  @moduledoc """
  OpenID Connect authentication provider for human users.

  Supports any OIDC Discovery provider (Keycloak, Google, Okta, Authentik,
  Kanidm, Microsoft Entra ID, etc.) via `Assent.Strategy.OIDC`, `Req`, and
  native Erlang/OTP crypto (`Assent.JWTAdapter.AssentJWT`).
  """
  @behaviour Notebook.Accounts.Provider

  import Ecto.Changeset, only: [apply_action: 2]

  alias Assent.HTTPAdapter.{HTTPRequest, HTTPResponse}
  alias Assent.JWTAdapter.AssentJWT
  alias Assent.Strategy.OIDC, as: AssentOIDC
  alias Notebook.Accounts
  alias Notebook.Accounts.{ExternalIdentity, ExternalPolicy, Scope}
  alias Notebook.OIDC.Config
  alias Notebook.Repo
  alias Notebook.Storage.Setting

  @setting "oidc"
  @secret "oidc.client_secret"
  @topic "oidc"
  @allowed_algs ~w(RS256 RS384 RS512 ES256 ES384 ES512 EdDSA)

  @doc "Subscribe to OIDC configuration changes."
  def subscribe, do: Phoenix.PubSub.subscribe(Notebook.PubSub, @topic)

  defp broadcast(msg), do: Phoenix.PubSub.broadcast(Notebook.PubSub, @topic, msg)

  @impl Notebook.Accounts.Provider
  @doc "The current OIDC configuration."
  def config do
    stored = stored()
    secret = secret()

    %Config{
      enabled: value_bool(stored["enabled"], env_bool("NOTEBOOK_OIDC_ENABLED", false)),
      name: pick(stored, "name", "NOTEBOOK_OIDC_NAME", "Single Sign-On"),
      issuer: pick(stored, "issuer", "NOTEBOOK_OIDC_ISSUER", ""),
      client_id: pick(stored, "client_id", "NOTEBOOK_OIDC_CLIENT_ID", ""),
      client_secret: nil,
      secret?: is_binary(secret) and secret != "",
      allowed_domains: pick(stored, "allowed_domains", "NOTEBOOK_OIDC_ALLOWED_DOMAINS", ""),
      auto_register:
        value_bool(stored["auto_register"], env_bool("NOTEBOOK_OIDC_AUTO_REGISTER", false))
    }
  end

  @impl Notebook.Accounts.Provider
  @doc "Whether OpenID Connect sign-in is currently enabled."
  def enabled?, do: config().enabled

  @impl Notebook.Accounts.Provider
  @doc "The account-resolution policy for OpenID Connect."
  def policy do
    cfg = config()

    %ExternalPolicy{
      allowed_domains: ExternalPolicy.parse_domains(cfg.allowed_domains),
      auto_register: cfg.auto_register,
      link_by_email: true
    }
  end

  @doc "A changeset for the OIDC configuration form."
  def change(%Config{} = config, attrs \\ %{}) do
    Config.changeset(config, attrs)
  end

  @doc """
  Saves OIDC settings for an admin.
  When enabling, the provider's discovery URL is probed first.
  """
  def save(%Scope{} = scope, attrs) do
    if Scope.admin?(scope) do
      save_for_admin(scope, attrs)
    else
      {:error, :forbidden}
    end
  end

  defp save_for_admin(scope, attrs) do
    current_secret = secret()
    config = %{config() | client_secret: nil, secret?: current_secret != nil}
    changeset = Config.changeset(config, attrs)

    with {:ok, new_config} <- apply_action(changeset, :save),
         :ok <- maybe_probe(new_config, changeset) do
      maybe_put_secret(attrs)
      persist_setting(scope, new_config)
      Accounts.ensure_password_login_when_no_providers(scope.user.id)
      broadcast({:oidc, :saved})
      {:ok, config()}
    end
  end

  defp maybe_put_secret(attrs) do
    new_secret = attrs["client_secret"] || attrs[:client_secret]

    if is_binary(new_secret) and String.trim(new_secret) != "" do
      Notebook.Secrets.put(@secret, String.trim(new_secret))
    end
  end

  defp persist_setting(scope, new_config) do
    value = %{
      "enabled" => new_config.enabled,
      "name" => new_config.name,
      "issuer" => new_config.issuer,
      "client_id" => new_config.client_id,
      "allowed_domains" => new_config.allowed_domains,
      "auto_register" => new_config.auto_register,
      "saved_by" => scope.user.id
    }

    Repo.insert!(%Setting{key: @setting, value: value},
      on_conflict: [set: [value: value, updated_at: DateTime.utc_now(:second)]],
      conflict_target: :key
    )
  end

  defp maybe_probe(%Config{enabled: true} = config, changeset) do
    case probe(config.issuer) do
      :ok ->
        :ok

      {:error, reason} ->
        {:error,
         changeset
         |> Ecto.Changeset.add_error(:issuer, "couldn't be reached: " <> describe_error(reason))
         |> Map.put(:action, :save)}
    end
  end

  defp maybe_probe(_config, _changeset), do: :ok

  @doc "Whether a given email matches the allowed domains."
  def domain_allowed?(email, allowed_domains \\ nil)

  def domain_allowed?(email, nil) do
    ExternalPolicy.domain_allowed?(config().allowed_domains, email)
  end

  def domain_allowed?(email, allowed_domains) do
    ExternalPolicy.domain_allowed?(allowed_domains, email)
  end

  ## Protocol & Verification (via Assent)

  @doc "Discovers OIDC configuration from the issuer URL."
  def discover(issuer) when is_binary(issuer) do
    base_url = String.trim_trailing(issuer, "/")
    req = %HTTPRequest{method: :get, url: base_url <> "/.well-known/openid-configuration"}
    opts = [http_adapter: http_adapter()]

    case Assent.HTTPAdapter.request(req, opts) do
      {:ok, %HTTPResponse{status: 200, body: body}} when is_map(body) ->
        validate_discovery(body, base_url)

      {:ok, %HTTPResponse{status: status}} ->
        {:error, "provider returned status #{status}"}

      {:error, %HTTPResponse{status: status}} ->
        {:error, "provider returned status #{status}"}

      {:error, reason} ->
        {:error, reason}
    end
  rescue
    e -> {:error, Exception.message(e)}
  end

  defp validate_discovery(body, base_url) do
    with true <- is_binary(body["issuer"]) || {:error, :missing_issuer},
         true <-
           String.trim_trailing(body["issuer"], "/") == base_url || {:error, :issuer_mismatch},
         true <- is_binary(body["authorization_endpoint"]) || {:error, :missing_auth_endpoint},
         true <- is_binary(body["token_endpoint"]) || {:error, :missing_token_endpoint},
         true <- is_binary(body["jwks_uri"]) || {:error, :missing_jwks_uri} do
      {:ok, body}
    end
  end

  @doc "Checks if the provider discovery URL can be contacted and parsed."
  def probe(issuer) do
    case discover(issuer) do
      {:ok, _metadata} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  @impl Notebook.Accounts.Provider
  @doc "Builds the authorization redirect URL for the configured OIDC provider."
  def authorize_url(redirect_uri) when is_binary(redirect_uri) do
    cfg = config()
    authorize_url(cfg.issuer, cfg.client_id, redirect_uri)
  end

  @doc """
  Builds the authorization redirect URL with PKCE, state, and nonce.
  """
  def authorize_url(issuer, client_id, redirect_uri) do
    with {:ok, metadata} <- discover(issuer) do
      metadata["issuer"]
      |> assent_config(
        client_id: client_id,
        redirect_uri: redirect_uri,
        openid_configuration: metadata
      )
      |> AssentOIDC.authorize_url()
    end
  end

  @impl Notebook.Accounts.Provider
  @doc """
  Completes the OIDC callback via Assent: validates CSRF state, exchanges the
  authorization code with PKCE, verifies the ID token signature & claims,
  fetches UserInfo if email or name is missing, and returns an `ExternalIdentity`.
  """
  def callback(params, session_params, redirect_uri) do
    cfg = config()

    with true <- cfg.enabled || {:error, :oidc_disabled},
         secret when is_binary(secret) and secret != "" <-
           secret() || {:error, :missing_client_secret},
         {:ok, metadata} <- discover(cfg.issuer),
         {:ok, %{user: claims}} <-
           run_callback(cfg, secret, metadata, params, session_params, redirect_uri) do
      {:ok,
       %ExternalIdentity{
         provider: "oidc",
         uid: to_string(claims["sub"]),
         issuer: to_string(claims["iss"] || metadata["issuer"]),
         email: claims["email"],
         email_verified: claims["email_verified"] in [true, "true", 1, "1"],
         name: claims["name"] || claims["preferred_username"]
       }}
    end
  end

  defp run_callback(cfg, secret, metadata, params, session_params, redirect_uri) do
    assent_cfg =
      assent_config(metadata["issuer"],
        client_id: cfg.client_id,
        client_secret: secret,
        client_authentication_method: client_auth_method(metadata),
        redirect_uri: redirect_uri,
        openid_configuration: metadata,
        session_params: session_params
      )

    AssentOIDC.callback(assent_cfg, params, __MODULE__)
  end

  @doc false
  def fetch_user(config, token) do
    openid_config = Keyword.fetch!(config, :openid_configuration)

    with {:ok, id_token} <- Assent.fetch_token_param(token, "id_token"),
         {:ok, alg} <- resolve_id_token_alg(id_token, openid_config),
         config = Keyword.put(config, :id_token_signed_response_alg, alg),
         {:ok, %{claims: claims}} <- AssentOIDC.validate_id_token(config, id_token) do
      {:ok, maybe_fetch_userinfo(claims, config, token, openid_config)}
    end
  end

  defp maybe_fetch_userinfo(claims, config, token, %{"userinfo_endpoint" => endpoint})
       when is_binary(endpoint) do
    if is_nil(claims["email"]) or is_nil(claims["name"]) do
      fetch_and_merge_userinfo(claims, config, token)
    else
      claims
    end
  end

  defp maybe_fetch_userinfo(claims, _config, _token, _openid_config), do: claims

  defp fetch_and_merge_userinfo(claims, config, token) do
    case AssentOIDC.fetch_userinfo(config, token) do
      {:ok, userinfo} when is_map(userinfo) -> Map.merge(userinfo, claims)
      _ -> claims
    end
  end

  defp resolve_id_token_alg(id_token, openid_config) do
    supported =
      case openid_config["id_token_signing_alg_values_supported"] do
        algs when is_list(algs) -> Enum.filter(algs, &(&1 in @allowed_algs))
        _ -> @allowed_algs
      end

    with [header_b64, _, _] <- String.split(id_token, "."),
         {:ok, header_json} <- Base.url_decode64(header_b64, padding: false),
         {:ok, %{"alg" => alg}} <- Jason.decode(header_json),
         true <- alg in supported do
      {:ok, alg}
    else
      _ -> {:ok, List.first(supported, "RS256")}
    end
  end

  defp client_auth_method(%{"token_endpoint_auth_methods_supported" => methods})
       when is_list(methods) do
    if "client_secret_basic" not in methods and "client_secret_post" in methods do
      :client_secret_post
    else
      :client_secret_basic
    end
  end

  defp client_auth_method(_metadata), do: :client_secret_basic

  defp assent_config(base_url, extra) do
    [
      base_url: base_url,
      authorization_params: [scope: "email profile"],
      nonce: true,
      code_verifier: true,
      http_adapter: http_adapter(),
      jwt_adapter: AssentJWT
    ]
    |> Keyword.merge(extra)
  end

  defp http_adapter do
    {Assent.HTTPAdapter.Req, req_options(receive_timeout: 10_000)}
  end

  defp req_options(opts) when is_list(opts) do
    config_opts = Keyword.get(Application.get_env(:notebook, __MODULE__, []), :req, [])
    Keyword.merge(opts, config_opts)
  end

  ## Helpers

  defp stored do
    case Repo.get(Setting, @setting) do
      %Setting{value: value} when is_map(value) -> value
      _ -> %{}
    end
  end

  defp secret do
    Notebook.Secrets.get(@secret) || env("NOTEBOOK_OIDC_CLIENT_SECRET")
  end

  defp pick(stored, key, env_name, default) do
    present(stored[key]) || env(env_name, default)
  end

  defp present(""), do: nil
  defp present(val), do: val

  defp env(name, default \\ nil) do
    case System.get_env(name) do
      nil -> default
      "" -> default
      val -> val
    end
  end

  defp env_bool(name, default) do
    case System.get_env(name) do
      nil -> default
      "" -> default
      val -> String.downcase(val) in ~w(true 1 yes)
    end
  end

  defp value_bool(val, _default) when is_boolean(val), do: val
  defp value_bool(_val, default), do: default

  defp describe_error(reason) when is_binary(reason), do: reason
  defp describe_error(reason) when is_exception(reason), do: Exception.message(reason)
  defp describe_error(reason), do: inspect(reason)
end
