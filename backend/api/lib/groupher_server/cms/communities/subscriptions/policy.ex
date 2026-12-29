defmodule GroupherServer.CMS.Communities.Subscriptions.Policy do
  @moduledoc """
  本人选择命令的社区准入与人数投影。

      Subs 命令 -> 社区准入 -> Gate -> 人数投影
  """

  import Ecto.Query

  alias GroupherServer.{CMS, CommandPipeline, Repo, Subs}
  alias CommandPipeline.StageContext
  alias CMS.Articles.{MutationLock, PostPublications}
  alias CMS.Model.{Community, CommunitySubscriber, PostPublication}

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

  @doc "在原范围的社区和域锁下复核本人读权限。"
  def authorize_post(%{thread: thread} = article, actor, scope) when thread in [:ticket, :doc] do
    with {:ok, fact} <- read_post(article, actor, scope),
         {:ok, _} <- MutationLock.lock_community_plan([article.id], [fact.community_id]),
         {:ok, _} <- Subs.lock_post_domain_in_transaction(fact.community_ref),
         {:ok, _} <- CMS.Gate.check_in_transaction(actor, :read, article.community) do
      read_post(article, actor, scope)
    end
  end

  def authorize_post(article, actor, scope) do
    with {:ok, fact} <- public_fact(article, scope),
         {:ok, _} <- MutationLock.lock_community_plan([article.id], [fact.community_id]),
         {:ok, _} <- Subs.lock_post_domain_in_transaction(fact.community_ref),
         %Community{} = site <- Repo.get(Community, fact.community_id),
         {:ok, _} <- CMS.Gate.check_in_transaction(actor, :read, article, site) do
      read_post(article, actor, scope)
    else
      nil -> {:error, :resource_unverified}
      {:error, _} = error -> error
    end
  end

  @doc "按请求路径的社区定位当前连续绑定，拒绝跨社区复用范围。"
  def post_scope(%{thread: :post, community: %Community{id: community_id}} = article, actor) do
    query =
      from(f in PostPublication,
        join: instance in CMS.Model.BindingInstance,
        on: instance.id == f.scope_ref,
        where: f.target_ref == ^article.id and f.community_id == ^community_id,
        where: is_nil(instance.closed_at)
      )

    case Repo.one(query) do
      %PostPublication{scope_ref: scope} ->
        read_post(article, actor, scope)

      nil ->
        {:error, :resource_unverified}
    end
  end

  def post_scope(%{thread: :ticket, community: %Community{} = site} = article, actor) do
    with {:ok, proof} <- CMS.Communities.PrivateMembers.context(site.id, actor.id),
         boundary = if(proof == :public, do: nil, else: proof.boundary),
         {:ok, %CMS.Model.BindingInstance{} = instance} <-
           CMS.Tickets.NoticeAuthority.subscription_binding(article.id, site, actor, boundary),
         true <-
           proof != :public or
             CMS.Tickets.NoticeAuthority.ticket_scope(article.id, site, nil) == {:ok, instance} do
      {:ok,
       %{
         scope_ref: instance.id,
         community_ref: instance.community_ref,
         community_id: instance.community_id,
         private_boundary: boundary,
         member_id: if(proof == :public, do: nil, else: proof.member_id),
         target_ref: article.id
       }}
    else
      _ -> {:error, :resource_unverified}
    end
  end

  def post_scope(%{thread: :doc, community: %Community{} = site} = article, actor) do
    CMS.DocTree.Publish.SubscriptionSource.scope(site, article, actor)
  end

  def post_scope(_, _), do: {:error, :resource_unverified}

  @doc "本人回执读回时重新验证原绑定和当前公开资格。"
  def read_post(%{thread: thread} = article, actor, scope) when thread in [:ticket, :doc] do
    case post_scope(article, actor) do
      {:ok, %{scope_ref: ^scope} = fact} -> {:ok, fact}
      _ -> {:error, :resource_unverified}
    end
  end

  def read_post(article, actor, scope) do
    with {:ok, fact} <- public_fact(article, scope),
         {:ok, _} <- read_allowed(actor, article, fact),
         {:ok, _} <- CMS.Communities.PrivateMembers.context(fact.community_id, actor.id) do
      {:ok, fact}
    end
  end

  defp read_allowed(actor, article, fact) do
    case Repo.get(Community, fact.community_id) do
      %Community{} = site ->
        CMS.Gate.access_check(actor, :read, %{id: article.id, thread: :post, community: site})

      nil ->
        {:error, :resource_unverified}
    end
  end

  defp public_fact(article, scope) do
    with %PostPublication{} = fact <-
           Repo.get_by(PostPublication, target_ref: article.id, scope_ref: scope),
         {:ok, proofs} <- PostPublications.verify([fact.occurrence_ref]),
         %{status: :public, fact: ^fact} <- proofs[fact.occurrence_ref] do
      {:ok, fact}
    else
      _ -> {:error, :resource_unverified}
    end
  end
end
