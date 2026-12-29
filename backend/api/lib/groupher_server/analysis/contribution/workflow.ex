defmodule GroupherServer.Analysis.Contribution.Workflow do
  @moduledoc """
  Owns contribution mutation transactions for users and communities.

      Contribution command
          -> transaction
          -> Persist facts / projection
          -> commit
          -> Effects cache and revalidation
  """

  import Ecto.Query
  import Helper.Utils, only: [done: 3]

  alias GroupherServer.{Accounts, Analysis, CMS, Repo}
  alias Accounts.Model.User
  alias CMS.Model.Community
  alias Analysis.Contribution.{Effects, Persist, Query}

  @doc """
  Records today's user contribution and refreshes the embedded digest.

  ## Examples

      Analysis.Contribution.Workflow.make_contribution(user)
  """
  @spec make_contribution(User.t()) :: {:ok, struct()} | {:error, term()}
  def make_contribution(%User{id: id}) do
    with {:ok, %{contribute: contribute, user: user}} <- transact_user(id) do
      Effects.revalidate_user(user)
      {:ok, contribute}
    end
  end

  @spec make_contribution(Community.t()) :: {:ok, term()} | {:error, term()}
  def make_contribution(%Community{} = community) do
    case Repo.transaction(fn ->
           with {:ok, contribute} <- Persist.record_community(community),
                digest <- Query.community_records(community) |> Query.digest_from_records(),
                {:ok, result} <-
                  CMS.communities_update_contribution_digest(
                    community,
                    digest,
                    Ecto.UUID.generate()
                  ) do
             %{contribute: contribute, community: result}
           else
             {:error, reason} -> Repo.rollback(reason)
           end
         end) do
      {:ok, %{contribute: contribute}} ->
        Effects.cache_community_later(community)
        {:ok, contribute}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Records a dated contribution within the caller's durable event transaction.

  The consumer claims the event checkpoint before calling this function.

  ## Examples

      Analysis.Contribution.Workflow.record_comment_in_transaction(actor_id, event_date)
  """
  def record_comment_in_transaction(user_id, %Date{} = date) do
    if Repo.in_transaction?() do
      case Repo.get(contribution_owner(), user_id) do
        nil -> {:ok, :user_removed}
        %User{} = user -> persist_user(user, date)
      end
    else
      {:error, :transaction_required}
    end
  end

  @doc """
  Refreshes the user cache after the event transaction commits.
  Callers that still own an open transaction defer cache refresh.

  ## Examples

      Analysis.Contribution.Workflow.revalidate_comment_user(actor_id)
  """
  def revalidate_comment_user(user_id) do
    if Repo.in_transaction?() do
      {:ok, :deferred}
    else
      case Repo.one(from(u in User, where: u.id == ^user_id, select: u.login)) do
        nil -> {:ok, :user_removed}
        login -> Effects.revalidate_user(%User{login: login})
      end
    end
  end

  defp persist_user(user, date) do
    with {:ok, contribute} <- Persist.record_user(user, date),
         {:ok, digest} <- Query.list_contributions_digest(user),
         {:ok, user} <- Accounts.profiles_refresh_contributions(user.id, digest) do
      {:ok, %{contribute: contribute, user: user}}
    end
  end

  defp contribution_owner do
    from(user in User, lock: "FOR NO KEY UPDATE")
  end

  defp transact_user(user_id) do
    Repo.transact(fn ->
      with {:ok, user} <- done(Repo.get(contribution_owner(), user_id), User, user_id) do
        persist_user(user, Helper.Datetime.today())
      end
    end)
  end
end
