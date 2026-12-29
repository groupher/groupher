defmodule GroupherServer.CMS.Communities.Subscriptions.Setup do
  @moduledoc """
  Internal setup/maintenance subscription workflow.

      Setup workflow -> transaction owner -> Persist -> counts/profile projection
  """

  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Repo}
  alias Accounts.Model.User
  alias CMS.Communities
  alias CMS.Communities.Subscriptions.Persist
  alias CMS.Model.Community
  alias Helper.{ORM, T}

  @doc "Creates the Community subscription and updates its subscriber projection."
  @spec subscribe(Community.t(), User.t()) :: T.domain_res(Community.t())
  def subscribe(%Community{} = community, %User{} = user) do
    result =
      Repo.transact(fn ->
        with %Community{} = locked_community <- lock_community(community.id),
             {:ok, _} <- Persist.subscribe(locked_community, user),
             {:ok, canonical} <- ORM.find(Community, locked_community.id),
             {:ok, canonical} <-
               Communities.Count.update(canonical, user, :subscribers_count, :inc),
             {:ok, _user} <- Accounts.profiles_update_subscribe_state(user) do
          {:ok, canonical}
        end
      end)

    revalidate_user(result, user)
  end

  @doc "Removes the Community subscription and updates its subscriber projection."
  @spec unsubscribe(Community.t(), User.t()) :: T.domain_res(Community.t())
  def unsubscribe(%Community{} = community, %User{} = user) do
    result =
      Repo.transact(fn ->
        with %Community{} = locked_community <- lock_community(community.id),
             {:ok, _} <- Persist.unsubscribe(locked_community, user),
             {:ok, canonical} <- ORM.find(Community, locked_community.id),
             {:ok, canonical} <-
               Communities.Count.update(canonical, user, :subscribers_count, :dec),
             {:ok, _user} <- Accounts.profiles_update_subscribe_state(user) do
          {:ok, canonical}
        end
      end)

    revalidate_user(result, user)
  end

  defp lock_community(community_id) do
    # Subscriber projections change no key fields. Metric events can still
    # reference the Community while subscription counters are being updated.
    Community
    |> where([community], community.id == ^community_id)
    |> lock("FOR NO KEY UPDATE")
    |> Repo.one()
  end

  defp revalidate_user({:ok, _value} = result, %User{login: login}) when is_binary(login) do
    GroupherServer.FrontDesk.revalidate_user(login)
    result
  end

  defp revalidate_user(result, _user), do: result
end
