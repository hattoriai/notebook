defmodule Notebook.Accounts.UserIdentity do
  @moduledoc """
  An external identity linked to a person:

    * `provider` - which configured provider the identity is from (`"oidc"`,
      `"github"`), matching the route key in `Notebook.Accounts.Providers`
    * `issuer` - the OIDC `iss` claim, or `nil` when the protocol has no issuer
    * `uid` - the provider's stable, immutable subject identifier (OIDC `sub`
      or numeric provider ID; never a mutable username or handle)
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "user_identities" do
    field :provider, :string
    field :uid, :string
    field :issuer, :string
    field :email, :string
    belongs_to :user, Notebook.Accounts.User

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(identity, attrs) do
    identity
    |> cast(attrs, [:provider, :issuer, :uid, :email])
    |> validate_required([:provider, :uid])
    |> unique_constraint([:provider, :issuer, :uid])
    |> unique_constraint([:provider, :uid])
  end
end
