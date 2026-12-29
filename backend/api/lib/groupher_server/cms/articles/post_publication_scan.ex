defmodule GroupherServer.CMS.Articles.PostPublicationScan do
  @moduledoc """
  隔离监听器逐页复核原公开 Post。WorkItem 完成与本页事实一起提交。

      原事件 -> 社区、域和文章锁 -> P1 与公开 Gate -> Match + 下一页
  """

  alias GroupherServer.{CMS, EventHub, Repo, Subs}
  alias CMS.Articles.{MutationLock, PostPublicationJoint, PostPublications}
  alias CMS.Model.Community
  alias EventHub.{Event, Meta}

  @test_build Application.compile_env(:groupher_server, :env) == :test
  @identity [:occurrence_ref, :target_ref, :scope_ref, :selection_ref, :community_ref]

  @doc "仅由显式隔离装配的 EventHub Runner 在已领取事务内调用。"
  def run(%Event{} = event) do
    if @test_build and Application.get_env(:groupher_server, :post_publication_joint, false) and
         Repo.in_transaction?() do
      scan(PostPublicationJoint.registry!(), event)
    else
      {:error, {:failed, :post_scan_disabled}}
    end
  end

  defp scan(registry, event) do
    with {:ok, root, cursor} <- original(registry, event),
         {:ok, fact, domain} <- locked_source(root),
         {:ok, next} <- claim_page(registry, fact, domain, root.id, cursor),
         {:ok, _} <- continue(registry, root, event.id, next) do
      {:ok, :completed}
    else
      {:error, :post_scan_terminated} ->
        {:ok, :completed}

      {:error, reason} when reason in [:post_scan_conflict, :match_conflict, :event_conflict] ->
        {:error, {:failed, reason}}

      {:error, _} ->
        {:error, {:retry, :post_scan_source_unavailable}}
    end
  end

  defp original(_, %Event{type: :post_first_visible} = event), do: {:ok, event, 0}

  defp original(registry, %Event{type: :subs_post_scan_page, payload: payload, meta: meta}) do
    with {:ok, root} <-
           EventHub.source_event(registry, payload.source_event_id, :post_first_visible, 1),
         true <- root.payload.occurrence_ref == payload.occurrence_ref,
         true <- meta.operation_ref == root.meta.operation_ref,
         true <- meta.occurred_at == root.meta.occurred_at,
         true <- meta.suboperation_ref == Integer.to_string(payload.after_condition_id) do
      {:ok, root, payload.after_condition_id}
    else
      false -> {:error, :post_scan_conflict}
      {:error, _} = error -> error
    end
  end

  @doc "在来源事务内锁定原范围及规则域，复核首发身份与公开状态。"
  def locked_source(event) do
    with {:ok, %{fact: fact, status: status, domain: domain_result}} <- locked_evidence(event),
         {:ok, :public} <- public_status(status),
         ref = fact.community_ref,
         {:ok, %{^ref => domain}} <- domain_result do
      {:ok, fact, domain}
    end
  end

  @doc "同锁序读取原发生、范围状态与域结果，供站内复核区分终局与缺证。"
  def locked_evidence(%Event{type: :post_first_visible, payload: payload, meta: meta}) do
    community_ref = payload.community_ref
    ids = [payload.target_ref]

    # Lock the original rule domain before the article. A closed binding can
    # still terminate the scan if its rule domain is no longer readable.
    with %Community{id: community_id} <- Repo.get_by(Community, ref: community_ref),
         {:ok, plan} <- MutationLock.lock_community_plan(ids, [community_id]),
         domain_result = Subs.boundaries_in_transaction([community_ref]),
         {:ok, :pass} <- MutationLock.lock_article_rows(ids),
         {:ok, :pass} <- MutationLock.verify_community_plan(plan),
         {:ok, proofs} <- PostPublications.verify([payload.occurrence_ref]),
         %{fact: fact, status: status} <- proofs[payload.occurrence_ref],
         true <- payload == Map.take(fact, @identity),
         true <- meta == original_meta(fact) do
      {:ok, %{fact: fact, status: status, domain: domain_result}}
    else
      false -> {:error, :post_scan_conflict}
      nil -> {:error, :post_scan_source_unavailable}
      {:error, _} = error -> error
    end
  end

  defp public_status(:public), do: {:ok, :public}
  defp public_status(:terminated), do: {:error, :post_scan_terminated}
  defp public_status(_), do: {:error, :post_scan_source_unavailable}

  # 当前 Post 的收件人 Gate 只放宽匿名所受的审核限制。候选查询还核验现存用户，
  # 因此在同一个原范围通过匿名 Gate 后无需逐人执行相同的公开读取。
  defp claim_page(registry, fact, domain, source_id, cursor) do
    with {:ok, page} <-
           Subs.claim_post_page_in_transaction(
             registry,
             fact,
             domain,
             source_id,
             cursor
           ) do
      {:ok, page.next}
    end
  end

  defp continue(_, _, _, nil), do: {:ok, :finished}

  defp continue(registry, root, parent_id, cursor) do
    payload = %{
      source_event_id: root.id,
      occurrence_ref: root.payload.occurrence_ref,
      after_condition_id: cursor
    }

    meta = %Meta{
      operation_ref: root.meta.operation_ref,
      occurred_at: root.meta.occurred_at,
      causation_id: parent_id,
      suboperation_ref: Integer.to_string(cursor)
    }

    EventHub.persist(registry, :subs_post_scan_page, 1, payload, meta)
  end

  defp original_meta(fact) do
    %Meta{
      operation_ref: fact.operation_ref,
      suboperation_ref: fact.suboperation_ref,
      occurred_at: fact.occurred_at
    }
  end
end
