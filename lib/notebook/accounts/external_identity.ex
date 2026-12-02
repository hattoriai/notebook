defmodule Notebook.Accounts.ExternalIdentity do
  @moduledoc """
  Normalized identity claims returned by an external authentication provider
  (`Notebook.Accounts.Provider`).
  """

  @enforce_keys [:provider, :uid]
  defstruct [:provider, :issuer, :uid, :email, :name, email_verified: false]

  @type t :: %__MODULE__{
          provider: String.t(),
          issuer: String.t() | nil,
          uid: String.t(),
          email: String.t() | nil,
          name: String.t() | nil,
          email_verified: boolean()
        }
end
