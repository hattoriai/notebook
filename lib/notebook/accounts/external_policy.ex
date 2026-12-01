defmodule Notebook.Accounts.ExternalPolicy do
  @moduledoc """
  Per-provider account resolution policy for `Notebook.Accounts.resolve_external_user/3`:

    * `allowed_domains` - list of permitted email domains (`[]` allows any domain)
    * `auto_register` - whether new users from this provider may join without an invitation
    * `link_by_email` - whether an unlinked external identity automatically links to an
      existing human user with the same verified email address
  """

  defstruct allowed_domains: [], auto_register: false, link_by_email: false

  @type t :: %__MODULE__{
          allowed_domains: [String.t()],
          auto_register: boolean(),
          link_by_email: boolean()
        }

  @doc "Parses a comma- or whitespace-separated domain string (or list) into lowercase domains."
  @spec parse_domains(String.t() | [String.t()] | nil) :: [String.t()]
  def parse_domains(nil), do: []

  def parse_domains(domains) when is_list(domains) do
    domains
    |> Enum.map(&(&1 |> to_string() |> String.trim() |> String.downcase()))
    |> Enum.reject(&(&1 == ""))
  end

  def parse_domains(str) when is_binary(str) do
    str
    |> String.split(~r/[,\s]+/, trim: true)
    |> Enum.map(&String.downcase/1)
  end

  @doc "Whether `email` matches the policy's `allowed_domains` (`[]` allows all)."
  @spec domain_allowed?(t() | String.t() | [String.t()] | nil, term()) :: boolean()
  def domain_allowed?(%__MODULE__{allowed_domains: domains}, email) do
    check_domain(parse_domains(domains), email)
  end

  def domain_allowed?(domains, email) do
    check_domain(parse_domains(domains), email)
  end

  defp check_domain([], email) when is_binary(email), do: String.contains?(email, "@")

  defp check_domain(domains, email) when is_binary(email) do
    case String.split(email, "@", parts: 2) do
      [_user, domain] when domain != "" ->
        downcased = String.downcase(domain)
        Enum.any?(domains, &(&1 == downcased))

      _ ->
        false
    end
  end

  defp check_domain(_domains, _email), do: false
end
