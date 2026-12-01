defmodule GroupherServer.CMS.Passport.Actor do
  @moduledoc """
  Authenticated user with the permission ceiling of the verified request credential.

      Verified request -> Actor -> Passport grant ceiling
  """

  alias GroupherServer.{Accounts, CMS}
  alias Accounts.Model.User
  alias CMS.Model.ApiToken
  alias CMS.Passport.Catalog

  @enforce_keys [:user]
  defstruct [:user, :api_token]

  def from_context(%{actor: actor}), do: actor
  def from_context(%{delegated_actor: %{user_actor: %User{} = user}}), do: %__MODULE__{user: user}
  def from_context(%{service_actor: _}), do: nil
  def from_context(%{cur_user: %User{} = user}), do: %__MODULE__{user: user}
  def from_context(_), do: nil

  def permits?(%__MODULE__{api_token: nil}, _scope, _action, _thread), do: true

  def permits?(
        %__MODULE__{
          user: %User{id: id},
          api_token: %ApiToken{user_id: id, community_id: cid, permissions: permissions}
        },
        {:community, cid},
        action,
        thread
      ) do
    with {:ok, %{scope: :community, grantable: true}} <- Catalog.get(action),
         {:ok, required} <- Catalog.requirements(action, thread) do
      Enum.all?([action | required], &(Map.get(permissions, &1) == true))
    else
      _ -> false
    end
  end

  def permits?(_, _, _, _), do: false
end
