defmodule NotebookWeb.ExternalAuthController do
  use NotebookWeb, :controller

  alias Assent.Strategy.{CallbackCSRFError, CallbackError}
  alias Notebook.Accounts
  alias Notebook.Accounts.Providers
  alias NotebookWeb.UserAuth

  def request(conn, %{"provider" => key} = params) do
    case Providers.fetch(key) do
      {:ok, provider} ->
        handle_request(conn, key, provider, params["invite"])

      :error ->
        render_not_found(conn)
    end
  end

  defp handle_request(conn, key, provider, invite) do
    if provider.enabled?() do
      start_auth_request(conn, key, provider, invite)
    else
      conn
      |> put_flash(:error, "Single Sign-On is not enabled.")
      |> redirect(to: ~p"/users/log-in")
    end
  end

  defp start_auth_request(conn, key, provider, invite) do
    redirect_uri = url(~p"/users/auth/#{key}/callback")

    case provider.authorize_url(redirect_uri) do
      {:ok, %{url: url, session_params: session_params}} ->
        conn
        |> put_session(:external_auth_session, %{provider: key, session_params: session_params})
        |> maybe_put_invite(invite)
        |> redirect(external: url)

      {:error, reason} ->
        conn
        |> put_flash(:error, "Could not start sign-in: #{describe(reason)}")
        |> redirect(to: ~p"/users/log-in")
    end
  end

  def callback(conn, %{"provider" => key} = params) do
    case Providers.fetch(key) do
      {:ok, provider} ->
        handle_callback(conn, key, provider, params)

      :error ->
        render_not_found(conn)
    end
  end

  defp handle_callback(conn, _key, _provider, %{"error" => error} = params) do
    conn = clear_auth_session(conn)
    desc = params["error_description"] || error

    conn
    |> put_flash(:error, "Sign-in was not completed: #{desc}")
    |> redirect(to: ~p"/users/log-in")
  end

  defp handle_callback(conn, key, provider, %{"code" => _code, "state" => _state} = params) do
    stored = get_session(conn, :external_auth_session)
    invite = get_session(conn, :external_auth_invite)
    conn = clear_auth_session(conn)

    case extract_session_params(stored, key) do
      {:ok, session_params} ->
        complete_login(conn, key, provider, params, session_params, invite)

      :error ->
        conn
        |> put_flash(:error, "Sign-in session expired. Please try again.")
        |> redirect(to: ~p"/users/log-in")
    end
  end

  defp handle_callback(conn, _key, _provider, _params) do
    conn
    |> clear_auth_session()
    |> put_flash(:error, "Invalid response from identity provider.")
    |> redirect(to: ~p"/users/log-in")
  end

  defp extract_session_params(%{provider: key, session_params: %{state: state} = params}, key)
       when is_binary(state) and state != "" do
    {:ok, params}
  end

  defp extract_session_params(_stored, _key), do: :error

  defp complete_login(conn, key, provider, params, session_params, invite) do
    redirect_uri = url(~p"/users/auth/#{key}/callback")

    case provider.callback(params, session_params, redirect_uri) do
      {:ok, identity} ->
        identity
        |> Accounts.resolve_external_user(provider.policy(), invite: invite)
        |> handle_user_resolution(conn)

      {:error, %CallbackCSRFError{}} ->
        conn
        |> put_flash(:error, "Invalid sign-in state. Please try again.")
        |> redirect(to: ~p"/users/log-in")

      {:error, %CallbackError{message: message}} ->
        conn
        |> put_flash(:error, "Sign-in was not completed: #{message}")
        |> redirect(to: ~p"/users/log-in")

      {:error, reason} ->
        conn
        |> put_flash(:error, "Authentication failed: #{describe(reason)}")
        |> redirect(to: ~p"/users/log-in")
    end
  end

  defp handle_user_resolution({:ok, user}, conn) do
    conn
    |> put_flash(:info, "Welcome, #{user.name}.")
    |> UserAuth.log_in_user(user, %{"remember_me" => "true"})
  end

  defp handle_user_resolution({:error, :domain_not_allowed}, conn) do
    conn
    |> put_flash(:error, "Your email domain is not permitted to join this notebook.")
    |> redirect(to: ~p"/users/log-in")
  end

  defp handle_user_resolution({:error, :unverified_email}, conn) do
    conn
    |> put_flash(:error, "Your email address must be verified by your identity provider.")
    |> redirect(to: ~p"/users/log-in")
  end

  defp handle_user_resolution({:error, :invite_only}, conn) do
    conn
    |> put_flash(
      :error,
      "This notebook is invite only. Ask one of its admins for an invitation."
    )
    |> redirect(to: ~p"/users/log-in")
  end

  defp handle_user_resolution({:error, %Ecto.Changeset{} = changeset}, conn) do
    message =
      Enum.map_join(changeset.errors, ", ", fn {field, {reason, _}} -> "#{field} #{reason}" end)

    conn
    |> put_flash(:error, "Could not create account: #{message}")
    |> redirect(to: ~p"/users/log-in")
  end

  defp handle_user_resolution({:error, reason}, conn) do
    conn
    |> put_flash(:error, "Could not complete sign-in: #{describe(reason)}")
    |> redirect(to: ~p"/users/log-in")
  end

  defp render_not_found(conn) do
    conn
    |> put_status(:not_found)
    |> put_view(html: NotebookWeb.ErrorHTML)
    |> render(:"404")
  end

  defp maybe_put_invite(conn, invite) when is_binary(invite) and invite != "" do
    put_session(conn, :external_auth_invite, invite)
  end

  defp maybe_put_invite(conn, _), do: conn

  defp clear_auth_session(conn) do
    conn
    |> delete_session(:external_auth_session)
    |> delete_session(:external_auth_invite)
  end

  defp describe(reason) when is_binary(reason), do: reason
  defp describe(reason) when is_exception(reason), do: Exception.message(reason)
  defp describe(reason), do: inspect(reason)
end
