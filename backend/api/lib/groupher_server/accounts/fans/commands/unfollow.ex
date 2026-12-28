defmodule GroupherServer.Accounts.Fans.Commands.Unfollow do
  @moduledoc """
  Owns the atomic unfollow relationship mutation.

      Facade -> Unfollow command -> Persist + Effects -> commit -> delivery
  """

  use GroupherServer.CommandPipeline

  alias GroupherServer.Accounts
  alias Accounts.Fans.{Effects, ErrorCat, Fact, Persist}
  alias Accounts.Model.User

  @pipeline operation: :accounts_fans_unfollow, access: :open, target: :user

  direct_pipeline execute_pipeline(user, follower) do
    prepare(fn -> Persist.prepare_pair(user, follower) end)

    change(fn %{user: user, target_user: target_user}, operation_ref ->
      with {:ok, %{user: user, target_user: target_user}} <- Persist.lock_pair(user, target_user),
           {:ok, relationship} <- Persist.delete_relationships(target_user, user),
           {:ok, fact} <- Fact.capture(:user_unfollowed, relationship, operation_ref),
           {:ok, target_user} <- Persist.update_follow_info(target_user, user, :remove),
           {:ok, _achievement} <- record_achievement(target_user, :dec),
           {:ok, _event} <- Effects.enqueue_event(fact) do
        {:ok, %{user: user, target_user: target_user, operation_ref: operation_ref}}
      else
        {:error, {:delete_follower_failed, _reason}} ->
          {:error, ErrorCat.already_did("already unfollowed")}

        {:error, _reason} = error ->
          error
      end
    end)

    present(fn %{user: user, target_user: target_user} = result ->
      _ = Effects.after_commit([user, target_user], result.operation_ref)
      {:ok, result.target_user}
    end)
  end

  @doc """
  Removes the follower relationship and its account effects.

  ## Examples

      Accounts.Fans.Commands.Unfollow.run(follower, target_user)
  """
  @spec run(User.t(), User.t()) :: {:ok, User.t()} | {:error, term()}
  def run(%User{} = user, %User{} = follower), do: execute_pipeline(user, follower)

  defp record_achievement(target_user, operation) do
    case Effects.record_achievement(target_user, operation) do
      {:ok, value} -> {:ok, value}
      {:error, _reason} -> {:error, ErrorCat.react_fails("follow achieve fails")}
    end
  end
end
