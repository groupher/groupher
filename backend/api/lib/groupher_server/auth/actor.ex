defmodule GroupherServer.Auth.Actor do
  @moduledoc """
  Authenticated user with the permission ceiling of the verified request credential.

      Verified request -> Actor -> Passport grant ceiling
  """

  alias GroupherServer.Accounts
  alias Accounts.Model.{ApiToken, User}

  @enforce_keys [:user]
  defstruct [:user, :api_token]

  def from_context(%{api_request: true, api_token: %ApiToken{user: %User{} = user} = token}) do
    %__MODULE__{user: user, api_token: token}
  end

  def from_context(%{api_request: true}), do: nil
  def from_context(%{delegated_actor: %{user_actor: %User{} = user}}), do: %__MODULE__{user: user}
  def from_context(%{service_actor: _}), do: nil
  def from_context(%{cur_user: %User{} = user}), do: %__MODULE__{user: user}
  def from_context(_), do: nil
end
