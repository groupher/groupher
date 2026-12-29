defmodule GroupherServer.Auth.Actor do
  @moduledoc """
  Authenticated user with the permission ceiling of the verified request credential.

      Verified request -> Actor -> Passport grant ceiling
  """

  alias GroupherServer.Accounts
  alias Accounts.Model.{Credential, User}

  @enforce_keys [:user]
  defstruct [:user, :credential, :grants]

  @doc "Finds the verified credential's preloaded grant for a community slug."
  def grant_for_community(%__MODULE__{credential: %{id: _}, grants: grants}, slug)
      when is_binary(slug) and is_list(grants) do
    Enum.find(grants, &(&1.community && &1.community.slug == slug))
  end

  def grant_for_community(_, _), do: nil

  def from_context(%{mcp_request: true, api_request: true}), do: nil

  def from_context(%{
        mcp_request: true,
        credential: %Credential{mode: :mcp, user: %User{} = user} = credential
      }) do
    %__MODULE__{user: user, credential: credential, grants: credential.grants}
  end

  def from_context(%{mcp_request: true}), do: nil

  def from_context(%{
        api_request: true,
        credential: %Credential{mode: :api, user: %User{} = user} = credential
      }) do
    %__MODULE__{user: user, credential: credential, grants: credential.grants}
  end

  def from_context(%{api_request: true}), do: nil
  def from_context(%{delegated_actor: %{user_actor: %User{} = user}}), do: %__MODULE__{user: user}
  def from_context(%{service_actor: _}), do: nil
  def from_context(%{cur_user: %User{} = user}), do: %__MODULE__{user: user}
  def from_context(_), do: nil
end
