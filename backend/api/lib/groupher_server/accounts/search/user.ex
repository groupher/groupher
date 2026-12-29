defmodule GroupherServer.Accounts.Search.User do
  @moduledoc """
  Lightweight user search by nickname or login.

  This is intentionally bounded for mention pickers and small search surfaces,
  not a full text-search pipeline.

  Business position:

      Accounts.Search -> Search.User -> bounded User query
  """

  import Ecto.Query, warn: false

  alias GroupherServer.{Accounts}
  alias Accounts.Model.User
  alias GroupherServer.Repo
  alias Helper.QueryBuilder.Text

  @search_items_count 15

  @doc """
  Searches users by nickname or login for bounded picker results.

  ## Examples

      GroupherServer.Accounts.Search.user("alice")
  """
  @spec search(String.t()) :: {:ok, [User.t()]} | {:error, any()}
  def search(name) do
    case Text.contains_any(Accounts.Profiles.List.registered(), [:nickname, :login], name) do
      {:ok, query} ->
        users =
          query |> order_by([user], desc: user.id) |> limit(@search_items_count) |> Repo.all()

        {:ok, users}

      {:error, _} = error ->
        error
    end
  end
end
