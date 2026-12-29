defmodule GroupherServer.Accounts.Profiles.SessionState do
  @moduledoc """
  Owns authenticated account-session bootstrap and its stable read model.

      authenticated User -> delegation subject -> session state
  """

  alias GroupherServer.Accounts
  alias Accounts.Model.User

  @doc """
  Returns the authenticated session state.

  ## Examples

      Accounts.Profiles.SessionState.bootstrap(user)
  """
  @spec bootstrap(User.t()) :: {:ok, map()} | {:error, term()}
  def bootstrap(%User{} = user) do
    {:ok,
     %{
       delegation_subject: Accounts.Profiles.delegation_subject(user),
       is_valid: true,
       user: user
     }}
  end
end
