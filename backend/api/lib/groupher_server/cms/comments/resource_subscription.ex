defmodule GroupherServer.CMS.Comments.ResourceSubscription do
  @moduledoc """
  隔离公开 Post 新评论的首次可见、原绑定和站内授权。

      社区准入 -> 规则域 -> 评论 Gate -> 原发生
  """

  alias GroupherServer.{CMS, EventHub, Repo, Subs}
  alias CMS.Articles.{MutationLock, PostPublications}
  alias CMS.Comments.{NoticeDelivery, NoticeFact, ResourceSolution}
  alias CMS.Model.{BindingInstance, Comment, PostPublication}

  @doc "在创建 Gate 取得文章准入前读锁原域。"
  def prepare(article_id, community_id) do
    if Subs.resource_enabled?() do
      CMS.Articles.PostPublicationJoint.prepare(:post, [article_id], community_id)
    else
      {:ok, :outside}
    end
  end

  @doc "只登记首次可见的顶层评论。原发生缺少连续 P1 时拒绝。"
  def register(source, %{role: "comment", scope_ref: scope}) do
    if Subs.resource_enabled?() do
      with %BindingInstance{closed_at: nil} = instance <- Repo.get(BindingInstance, scope),
           {:ok, domains} <- Subs.boundaries_in_transaction([instance.community_ref]),
           {:ok, _} <- publication(instance),
           domain = Map.fetch!(domains, instance.community_ref) do
        case domain.post_enabled_from_boundary do
          nil -> {:ok, :disabled}
          _ -> Subs.register_post_resource_in_transaction(source, instance, domain)
        end
      else
        nil -> {:error, :resource_unverified}
        {:error, _} = error -> error
      end
    else
      {:ok, :outside}
    end
  end

  def register(_, _), do: {:ok, :outside}

  @doc "从原 CMS 发生及已锁定的范围取得真实条件起点和当前状态。"
  def locked(%{type: :subs_post_solution_scan} = source) do
    data = source.payload

    with true <- Repo.in_transaction?() and Subs.resource_enabled?(),
         true <- is_nil(source.meta.causation_id) and source.meta.suboperation_ref == "first",
         %BindingInstance{} = instance <- Repo.get(BindingInstance, data.scope_ref),
         true <-
           instance.article_id == data.target_ref and instance.community_ref == data.community_ref,
         {:ok, plan} <-
           MutationLock.lock_community_plan([instance.article_id], [instance.community_id]),
         {:ok, domains} <- Subs.boundaries_in_transaction([instance.community_ref]),
         {:ok, :pass} <- MutationLock.lock_article_rows([instance.article_id]),
         {:ok, :pass} <- MutationLock.verify_community_plan(plan),
         {:ok, publication} <- publication(instance),
         true <- is_nil(publication.private_boundary) == is_nil(data[:private_boundary]),
         {:ok, proofs} <- PostPublications.verify([publication.occurrence_ref]),
         {:ok, %{log: log, actor_id: actor_id}} <- ResourceSolution.verify(data, source.meta),
         true <- log.community_id == instance.community_id do
      fact = %{
        target_ref: instance.article_id,
        community_ref: instance.community_ref,
        scope_ref: instance.id,
        option_type: :post_solution,
        community_id: instance.community_id,
        private_boundary: data[:private_boundary],
        occurrence_ref: log.event_ref,
        operation_ref: log.operation_ref,
        occurred_at: log.occurred_at,
        selection_ref: publication.selection_ref,
        resource_occurrence: "solution:" <> log.event_ref,
        rule_boundary: data.boundary,
        post_generation: data.generation,
        post_enabled_from_boundary: data.enabled_from,
        actor_id: actor_id,
        instance: instance
      }

      state =
        case proofs[publication.occurrence_ref].status do
          :public -> :public
          :terminated -> :closed
          :unavailable -> :hidden
        end

      {:ok, state, fact, Map.fetch!(domains, instance.community_ref)}
    else
      false -> {:error, :invalid_source}
      {:ok, %PostPublication{}} -> {:error, :invalid_source}
      nil -> {:error, :resource_unverified}
      {:error, _} = error -> error
    end
  end

  def locked(source) do
    data = source.payload

    with true <- Repo.in_transaction?() and Subs.resource_enabled?(),
         {:ok, opened} <-
           EventHub.source_event(NoticeFact.registry!(), data.origin_ref, :post_comment_opened, 1),
         true <- source.meta.causation_id == opened.id and source.meta.suboperation_ref == "first",
         true <-
           source.meta.operation_ref == opened.meta.operation_ref and
             source.meta.occurred_at == opened.meta.occurred_at,
         %BindingInstance{} = instance <- Repo.get(BindingInstance, data.scope_ref),
         true <-
           instance.article_id == data.target_ref and instance.community_ref == data.community_ref,
         true <-
           opened.payload.scope_ref == instance.id and
             opened.payload.physical_binding_id == instance.physical_binding_id and
             opened.payload.article_ref == instance.article_id,
         {:ok, plan} <-
           MutationLock.lock_community_plan([instance.article_id], [instance.community_id]),
         {:ok, domains} <- Subs.boundaries_in_transaction([instance.community_ref]),
         {:ok, :pass} <- MutationLock.lock_article_rows([instance.article_id]),
         {:ok, :pass} <- MutationLock.verify_community_plan(plan),
         {:ok, publication} <- publication(instance),
         true <- is_nil(publication.private_boundary) == is_nil(data[:private_boundary]),
         {:ok, state} <- visibility(opened, instance, data[:private_boundary]) do
      fact = %{
        target_ref: instance.article_id,
        community_ref: instance.community_ref,
        scope_ref: instance.id,
        option_type: :post_comment,
        actor_id: opened.payload.actor_id,
        community_id: instance.community_id,
        private_boundary: data[:private_boundary],
        occurrence_ref: opened.id,
        operation_ref: opened.meta.operation_ref,
        occurred_at: opened.meta.occurred_at,
        selection_ref: publication.selection_ref,
        resource_occurrence: Integer.to_string(opened.payload.comment_id),
        rule_boundary: data.boundary,
        post_generation: data.generation,
        post_enabled_from_boundary: data.enabled_from,
        opened: opened,
        instance: instance
      }

      {:ok, state, fact, Map.fetch!(domains, instance.community_ref)}
    else
      false -> {:error, :invalid_source}
      {:ok, %PostPublication{}} -> {:error, :invalid_source}
      nil -> {:error, :resource_unverified}
      {:error, _} = error -> error
    end
  end

  defp publication(instance) do
    with %PostPublication{} = fact <- Repo.get_by(PostPublication, scope_ref: instance.id),
         true <-
           fact.target_ref == instance.article_id and fact.community_ref == instance.community_ref,
         {:ok, proofs} <- PostPublications.verify([fact.occurrence_ref]),
         %{status: state} when state in [:public, :terminated, :unavailable] <-
           proofs[fact.occurrence_ref] do
      {:ok, fact}
    else
      _ -> {:error, :resource_unverified}
    end
  end

  defp visibility(opened, instance, boundary) do
    with %Comment{root_comment_id: nil} = comment <- Repo.get(Comment, opened.payload.comment_id),
         {:ok, role} <- NoticeFact.role(comment),
         data = Map.merge(opened.payload, role),
         data =
           Map.merge(data, %{
             recipient_id: role.role_recipient,
             private_boundary: boundary,
             occurrence_ref: Integer.to_string(comment.id),
             community_ref: instance.community_ref
           }),
         {:ok, state} <- NoticeDelivery.subscription_state(data, opened.meta, instance) do
      {:ok, if(state == :visible, do: :public, else: state)}
    else
      _ -> {:error, :resource_unverified}
    end
  end

  @doc "同一收件人复用原评论发生；作者自己的评论不提醒自己。"
  def reconcile(%{opened: %{payload: %{actor_id: id}}}, %{recipient_id: id}, _, _) do
    {:ok, :self_authored}
  end

  def reconcile(%{actor_id: id}, %{recipient_id: id}, _, _), do: {:ok, :self_authored}

  def reconcile(%{option_type: :post_solution} = fact, match, state, eligibility) do
    ResourceSolution.reconcile(fact, match, state, eligibility)
  end

  def reconcile(fact, match, state, eligibility) do
    NoticeDelivery.reconcile_subscription(fact, match, state, eligibility)
  end

  @doc "以已登记首次可见为界，原评论删除和可见性变化只登记范围意图。"
  def recheck(%Comment{root_comment_id: nil} = comment, operation, changed)
      when changed in [:all, :self] do
    if Subs.resource_enabled?() do
      case Repo.get_by(EventHub.Model.Event,
             type: "post_comment_opened",
             business_key: Jason.encode!([comment.id])
           ) do
        nil ->
          {:ok, :outside}

        marker ->
          Subs.recheck_post_comment_in_transaction(
            comment.id,
            marker.payload["scope_ref"],
            operation
          )
      end
    else
      {:ok, :outside}
    end
  end

  def recheck(_, _, _), do: {:ok, :outside}

  @doc "按原收件人查找直接事件，不借用另一版的提及。"
  def direct_source(fact, recipient_id) do
    opened = fact.opened

    key =
      Jason.encode!([
        opened.payload.comment_id,
        recipient_id,
        fact.scope_ref,
        fact.resource_occurrence
      ])

    case Repo.get_by(EventHub.Model.Event, type: "post_comment_noticed", business_key: key) do
      nil -> {:ok, nil}
      event -> EventHub.source_event(NoticeFact.registry!(), event.id, :post_comment_noticed, 1)
    end
  end
end
