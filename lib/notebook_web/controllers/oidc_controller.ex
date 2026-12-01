defmodule NotebookWeb.OIDCController do
  use NotebookWeb, :controller

  alias Assent.Strategy.{CallbackCSRFError, CallbackError}
  alias Notebook.{Accounts, OIDC}
  alias NotebookWeb.UserAuth

  def request(conn, params) do
    config = OIDC.config()

    if config.enabled do
      start_oidc_request(conn, config, params["invite"])
    else
      conn
      |> put_flash(:error, "Single Sign-On is not enabled.")
      |> redirect(to: ~p"/users/log-in")
    end
  end

  defp start_oidc_request(conn, config, invite) do
    redirect_uri = url(~p"/users/oidc/callback")

    case OIDC.authorize_url(config.issuer, config.client_id, redirect_uri) do
      {:ok, %{url: url, session_params: session_params}} ->
        conn
        |> put_session(:oidc_session_params, session_params)
        |> maybe_put_invite(invite)
        |> redirect(external: url)

      {:error, reason} ->
        conn
        |> put_flash(:error, "Could not start sign-in: #{describe(reason)}")
        |> redirect(to: ~p"/users/log-in")
    end
  end

  def callback(conn, %{"error" => error} = params) do
    conn = clear_oidc_session(conn)
    desc = params["error_description"] || error

    conn
    |> put_flash(:error, "Sign-in was not completed: #{desc}")
    |> redirect(to: ~p"/users/log-in")
  end

  def callback(conn, %{"code" => _code, "state" => _state} = params) do
    session_params = get_session(conn, :oidc_session_params)
    invite = get_session(conn, :oidc_invite)
    conn = clear_oidc_session(conn)

    if valid_session_params?(session_params) do
      complete_login(conn, params, session_params, invite)
    else
      conn
      |> put_flash(:error, "Sign-in session expired. Please try again.")
      |> redirect(to: ~p"/users/log-in")
    end
  end

  def callback(conn, _params) do
    conn
    |> clear_oidc_session()
    |> put_flash(:error, "Invalid response from identity provider.")
    |> redirect(to: ~p"/users/log-in")
  end

  defp valid_session_params?(%{state: state}) when is_binary(state) and state != "", do: true
  defp valid_session_params?(_), do: false

  defp complete_login(conn, params, session_params, invite) do
    redirect_uri = url(~p"/users/oidc/callback")

    case OIDC.callback(params, session_params, redirect_uri) do
      {:ok, claims} ->
        claims
        |> Accounts.resolve_oidc_user(invite: invite)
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

  defp handle_user_resolution({:error, reason}, conn) do
    conn
    |> put_flash(:error, "Could not complete sign-in: #{describe(reason)}")
    |> redirect(to: ~p"/users/log-in")
  end

  defp maybe_put_invite(conn, invite) when is_binary(invite) and invite != "" do
    put_session(conn, :oidc_invite, invite)
  end

  defp maybe_put_invite(conn, _), do: conn

  defp clear_oidc_session(conn) do
    conn
    |> delete_session(:oidc_session_params)
    |> delete_session(:oidc_invite)
  end

  defp describe(reason) when is_binary(reason), do: reason
  defp describe(reason) when is_exception(reason), do: Exception.message(reason)
  defp describe(reason), do: inspect(reason)
end
