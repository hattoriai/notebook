defmodule NotebookWeb.OIDCController do
  use NotebookWeb, :controller

  alias Notebook.{Accounts, OIDC}
  alias NotebookWeb.UserAuth

  def request(conn, params) do
    config = OIDC.config()

    if config.enabled do
      redirect_uri = url(~p"/users/oidc/callback")

      case OIDC.authorize_url(config.issuer, config.client_id, redirect_uri) do
        {:ok, %{url: url, state: state, nonce: nonce, code_verifier: verifier}} ->
          conn
          |> put_session(:oidc_state, state)
          |> put_session(:oidc_nonce, nonce)
          |> put_session(:oidc_code_verifier, verifier)
          |> maybe_put_invite(params["invite"])
          |> redirect(external: url)

        {:error, reason} ->
          conn
          |> put_flash(:error, "Could not start sign-in: #{describe(reason)}")
          |> redirect(to: ~p"/users/log-in")
      end
    else
      conn
      |> put_flash(:error, "Single Sign-On is not enabled.")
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

  def callback(conn, %{"code" => code, "state" => state}) do
    session_state = get_session(conn, :oidc_state)
    nonce = get_session(conn, :oidc_nonce)
    code_verifier = get_session(conn, :oidc_code_verifier)
    invite = get_session(conn, :oidc_invite)
    conn = clear_oidc_session(conn)

    case verify_state(session_state, state) do
      :ok ->
        complete_login(conn, code, code_verifier, nonce, invite)

      {:error, message} ->
        conn
        |> put_flash(:error, message)
        |> redirect(to: ~p"/users/log-in")
    end
  end

  def callback(conn, _params) do
    conn
    |> clear_oidc_session()
    |> put_flash(:error, "Invalid response from identity provider.")
    |> redirect(to: ~p"/users/log-in")
  end

  defp verify_state(session_state, _state)
       when not is_binary(session_state) or session_state == "" do
    {:error, "Sign-in session expired. Please try again."}
  end

  defp verify_state(session_state, state) do
    if Plug.Crypto.secure_compare(session_state, state) do
      :ok
    else
      {:error, "Invalid sign-in state. Please try again."}
    end
  end

  defp complete_login(conn, code, code_verifier, nonce, invite) do
    redirect_uri = url(~p"/users/oidc/callback")

    case OIDC.authenticate(code, code_verifier, nonce, redirect_uri) do
      {:ok, claims} ->
        claims
        |> Accounts.resolve_oidc_user(invite: invite)
        |> handle_user_resolution(conn)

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
    |> delete_session(:oidc_state)
    |> delete_session(:oidc_nonce)
    |> delete_session(:oidc_code_verifier)
    |> delete_session(:oidc_invite)
  end

  defp describe(reason) when is_binary(reason), do: reason
  defp describe(reason), do: inspect(reason)
end
