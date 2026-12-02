defmodule NotebookWeb.RegistrationController do
  use NotebookWeb, :controller

  alias Notebook.{Accounts, Invitations}
  alias Notebook.Accounts.Providers
  alias NotebookWeb.UserAuth

  def create(conn, %{"user" => params} = all) do
    if Accounts.password_login?() do
      register_with_password(conn, params, all["invite"])
    else
      conn
      |> put_flash(
        :error,
        "Password registration is disabled. Please sign in with #{Providers.primary_name()}."
      )
      |> redirect(to: ~p"/users/log-in")
    end
  end

  defp register_with_password(conn, params, invite) do
    case Invitations.register(params, invite) do
      {:ok, user} ->
        conn
        |> put_flash(:info, "Welcome to Notebook, #{user.name}.")
        |> UserAuth.log_in_user(user)

      {:error, :invite_only} ->
        conn
        |> put_flash(:error, "This notebook is invite only, and this link does not work.")
        |> redirect(to: ~p"/users/register")

      {:error, changeset} ->
        message =
          Enum.map_join(changeset.errors, ", ", fn {field, {reason, _}} ->
            "#{field} #{reason}"
          end)

        conn
        |> put_flash(:error, message)
        |> redirect(to: register_path(invite))
    end
  end

  defp register_path(invite) when is_binary(invite) and invite != "",
    do: ~p"/users/register?#{[invite: invite]}"

  defp register_path(_invite), do: ~p"/users/register"
end
