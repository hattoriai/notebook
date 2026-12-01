defmodule Notebook.Accounts.Provider do
  @moduledoc """
  Behaviour implemented by external sign-in providers (such as `Notebook.OIDC`).
  """

  alias Notebook.Accounts.{ExternalIdentity, ExternalPolicy}

  @callback config() :: map()
  @callback enabled?() :: boolean()
  @callback authorize_url(redirect_uri :: String.t()) ::
              {:ok, %{url: String.t(), session_params: map()}} | {:error, term()}
  @callback callback(params :: map(), session_params :: map(), redirect_uri :: String.t()) ::
              {:ok, ExternalIdentity.t()} | {:error, term()}
  @callback policy() :: ExternalPolicy.t()
end
