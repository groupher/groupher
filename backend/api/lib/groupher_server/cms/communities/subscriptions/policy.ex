defmodule GroupherServer.CMS.Communities.Subscriptions.Policy do
  @moduledoc """
  本人选择命令的社区准入与人数投影。

      Subs 命令 -> 社区准入 -> Gate -> 人数投影
  """

  import Ecto.Query

  alias GroupherServer.{CMS, CommandPipeline, Repo, Subs}
  alias CommandPipeline.StageContext
  alias CMS.Model.{Community, CommunitySubscriber}

  @doc "先锁社区生命周期，再由 Gate 复核当前社区。旧关系尚未处置时拒绝接入。"
  def authorize(actor, %Community{} = community) do
    with true <- Subs.enabled?(),
         {:ok, _} <- CMS.Articles.MutationLock.lock_community_plan([], [community.id]),
         {:ok, canonical} <- CMS.Gate.check_in_transaction(actor, :read, community) do
      if Repo.exists?(from(s in CommunitySubscriber, where: s.community_id == ^canonical.id)) do
        {:error, :existing_subscriptions_unresolved}
      else
        {:ok, canonical}
      end
    else
      false -> {:error, :subs_disabled}
      {:error, _} = error -> error
    end
  end

  @doc "仅允许已授权命令在原事务中更新聚合人数。"
  def project_count(%Community{} = community, count) when is_integer(count) and count >= 0 do
    if Subs.enabled?() and Repo.in_transaction?() and StageContext.current() == :change do
      Repo.update(Ecto.Changeset.change(community, subscribers_count: count))
    else
      {:error, :subscription_command_required}
    end
  end
end
