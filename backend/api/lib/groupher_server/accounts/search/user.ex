defmodule GroupherServer.Accounts.Search.User do
  @moduledoc """
  Lightweight user search by nickname or login.

  This is intentionally bounded for mention pickers and small search surfaces,
  not a full text-search pipeline.

  Business position:

      Accounts.Search -> Search.User -> bounded User query
  """

  import Ecto.Query, warn: false
  import Helper.Utils, only: [done: 1]

  alias GroupherServer.{Accounts}
  alias Accounts.Model.User
  alias GroupherServer.Repo

  @search_items_count 15

  @doc """
  Searches users by nickname or login for bounded picker results.

  ## Examples

      GroupherServer.Accounts.Search.user("alice")
  """
  @spec search(String.t()) :: {:ok, [User.t()]} | {:error, any()}
  def search(name) do
    query =
      Accounts.Profiles.List.registered()
      |> where([u], ilike(u.nickname, ^"%#{name}%") or ilike(u.login, ^"%#{name}%"))

    query
    |> order_by([user], desc: user.id)
    |> limit(@search_items_count)
    |> Repo.all()
    |> done()
  end
end
