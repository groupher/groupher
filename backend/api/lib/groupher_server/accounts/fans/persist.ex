defmodule GroupherServer.Accounts.Fans.Persist do
  @moduledoc """
  Owns follower relationship rows and denormalized user counters.

  This module exposes database primitives only. It never opens a transaction,
  performs admission, emits events, or revalidates caches; Follow/Unfollow
  Commands own those boundaries.

      canonical users
          -> relationship rows
          -> user follower/following metadata
  """

  import Ecto.Query

  alias GroupherServer.{Accounts, Repo}
  alias Accounts.Model
  alias Model.{User, UserFollower, UserFollowing}
  alias Accounts.Fans.ErrorCat
  alias Helper.{ORM, T}

  @doc """
  校验操作双方的稳定账户身份。

  ## Examples

      Accounts.Fans.Persist.prepare_pair(actor, target)
  """
  @spec prepare_pair(User.t(), User.t()) :: {:ok, map()} | {:error, term()}
  def prepare_pair(%User{} = user, %User{} = target) do
    cond do
      user.id == target.id ->
        {:error, ErrorCat.self_conflict("can't follow yourself")}

      not is_integer(user.id) or not is_integer(target.id) ->
        {:error, ErrorCat.not_exist("User")}

      true ->
        {:ok, %{user: user, target_user: target}}
    end
  end

  @doc """
  事务内按稳定顺序锁定并重读双方，拒绝登录名与账户身份不一致的请求。

  ## Examples

      Accounts.Fans.Persist.lock_pair(actor, target)
  """
  @spec lock_pair(User.t(), User.t()) :: {:ok, map()} | {:error, term()}
  def lock_pair(%User{} = actor, %User{} = target) do
    ids = [actor.id, target.id]

    users =
      Repo.all(from(u in User, where: u.id in ^ids, order_by: u.id, lock: "FOR NO KEY UPDATE"))
      |> Map.new(&{&1.id, &1})

    with %User{login: actor_login} = user <- users[actor.id],
         %User{login: target_login} = recipient <- users[target.id],
         true <- actor_login == actor.login and target_login == target.login do
      {:ok, %{user: user, target_user: recipient}}
    else
      _ -> {:error, ErrorCat.not_exist("User")}
    end
  end

  @doc """
  Inserts both directions of a follower relationship.

  ## Examples

      Accounts.Fans.Persist.insert_relationships(target_user, follower)
  """
  @spec insert_relationships(User.t(), User.t()) ::
          T.domain_res(%{follower: UserFollower.t(), following: UserFollowing.t()})
  def insert_relationships(%User{} = target_user, %User{} = user) do
    case %UserFollower{}
         |> UserFollower.changeset(%{user_id: target_user.id, follower_id: user.id})
         |> Repo.insert() do
      {:ok, follower} ->
        case %UserFollowing{}
             |> UserFollowing.changeset(%{user_id: user.id, following_id: target_user.id})
             |> Repo.insert() do
          {:ok, following} -> {:ok, %{follower: follower, following: following}}
          {:error, reason} -> {:error, {:insert_following_failed, reason}}
        end

      {:error, reason} ->
        {:error, {:insert_follower_failed, reason}}
    end
  end

  @doc """
  Deletes both directions of a follower relationship.

  ## Examples

      Accounts.Fans.Persist.delete_relationships(target_user, follower)
  """
  @spec delete_relationships(User.t(), User.t()) :: {:ok, UserFollower.t()} | {:error, term()}
  def delete_relationships(%User{} = target_user, %User{} = user) do
    query =
      from(f in UserFollower,
        where: f.user_id == ^target_user.id and f.follower_id == ^user.id,
        lock: "FOR UPDATE"
      )

    case Repo.one(query) do
      nil -> {:error, {:delete_follower_failed, :missing}}
      follower -> delete_pair(follower, target_user, user)
    end
  end

  defp delete_pair(follower, target_user, user) do
    with {:ok, deleted} <- Repo.delete(follower),
         {:ok, _} <-
           ORM.findby_delete!(UserFollowing, %{user_id: user.id, following_id: target_user.id}) do
      {:ok, deleted}
    end
  end

  @doc """
  Updates follower/following counters and embedded relationship IDs.

  ## Examples

      Accounts.Fans.Persist.update_follow_info(target_user, follower, :add)
  """
  @spec update_follow_info(User.t(), User.t(), :add | :remove) ::
          {:ok, User.t()} | {:error, term()}
  def update_follow_info(%User{} = target_user, %User{} = user, operation) do
    with {:ok, user} <- ORM.fill_meta(user),
         {:ok, target_user} <- ORM.fill_meta(target_user),
         {:ok, follower_user_ids, following_user_ids} <-
           relationship_ids(target_user, user, operation),
         {:ok, target_user} <-
           ORM.update(target_user, %{followers_count: length(follower_user_ids)}),
         {:ok, target_user} <-
           ORM.update_meta(target_user, %{follower_user_ids: follower_user_ids}),
         {:ok, _user} <- ORM.update(user, %{followings_count: length(following_user_ids)}),
         {:ok, _user} <- ORM.update_meta(user, %{following_user_ids: following_user_ids}) do
      {:ok, target_user}
    end
  end

  defp relationship_ids(target_user, user, :add) do
    {:ok, Enum.uniq(target_user.meta.follower_user_ids ++ [user.id]),
     Enum.uniq(user.meta.following_user_ids ++ [target_user.id])}
  end

  defp relationship_ids(target_user, user, :remove) do
    {:ok, Enum.uniq(target_user.meta.follower_user_ids -- [user.id]),
     Enum.uniq(user.meta.following_user_ids -- [target_user.id])}
  end
end
