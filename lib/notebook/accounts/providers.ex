defmodule Notebook.Accounts.Providers do
  @moduledoc """
  Fixed registry of supported external authentication providers, keyed by their
  URL path segment (`/users/auth/:provider`).

  Resolving providers from a static map ensures user-supplied path parameters
  are never converted into atoms or arbitrary module names.
  """

  @providers %{
    "oidc" => Notebook.OIDC
  }

  @doc "Looks up a provider module by its route key (`\"oidc\"`, etc.)."
  @spec fetch(String.t()) :: {:ok, module()} | :error
  def fetch(key) when is_binary(key), do: Map.fetch(@providers, key)
  def fetch(_), do: :error

  @doc "Whether the given provider key exists and is currently enabled."
  @spec enabled?(String.t()) :: boolean()
  def enabled?(key) do
    case fetch(key) do
      {:ok, mod} -> mod.enabled?()
      :error -> false
    end
  end

  @doc """
  The enabled providers, ordered by route key, for the sign-in pages: each
  with its `key` (the `/users/auth/:provider` segment), display `name`, and
  whether it lets new people join without an invitation (`auto_register`).
  """
  @spec enabled() :: [%{key: String.t(), name: String.t(), auto_register: boolean()}]
  def enabled do
    for {key, mod} <- Enum.sort(@providers), mod.enabled?() do
      %{
        key: key,
        name: Map.get(mod.config(), :name, "Single Sign-On"),
        auto_register: mod.policy().auto_register
      }
    end
  end

  @doc "The route keys of the enabled providers."
  @spec enabled_keys() :: [String.t()]
  def enabled_keys do
    for {key, mod} <- Enum.sort(@providers), mod.enabled?(), do: key
  end

  @doc "Whether at least one external provider is currently enabled."
  @spec any_enabled?() :: boolean()
  def any_enabled? do
    Enum.any?(@providers, fn {_key, mod} -> mod.enabled?() end)
  end

  @doc "Whether any enabled external provider allows automatic registration without an invite."
  @spec auto_register_enabled?() :: boolean()
  def auto_register_enabled? do
    Enum.any?(@providers, fn {_key, mod} -> mod.enabled?() and mod.policy().auto_register end)
  end

  @doc "Display name of the first enabled external provider, or a generic fallback."
  @spec primary_name() :: String.t()
  def primary_name do
    Enum.find_value(@providers, "Single Sign-On", fn {_key, mod} ->
      if mod.enabled?(), do: Map.get(mod.config(), :name, "Single Sign-On")
    end)
  end
end
