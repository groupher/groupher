defmodule GroupherServer.CMS.Articles.PostRecovery do
  @moduledoc """
  普通文章回收站恢复事务登记原 P1 的订阅续扫。

      真实恢复 -> 原 P1 和截止 -> 原授权条件页 -> 站内投影
  """

  import Ecto.Query

  alias GroupherServer.{CMS, EventHub, Repo, Subs}
  alias CMS.Articles.PostPublicationScan
  alias CMS.Model.{ArticleLifecycle, BindingInstance, PostPublication}
  alias EventHub.{Meta, Model}

  @doc "在原普通恢复事务内登记当期工作。缺截止、超期或原绑定关闭都不登记。"
  def register(%{thread: :post, id: article}, community_id, lifecycle, operation_ref) do
    with {:ok, registry} <- EventHub.live_registry(:post_subscriptions),
         %PostPublication{} = fact <-
           Repo.one(
             from(f in PostPublication,
               join: b in BindingInstance,
               on: b.id == f.scope_ref and is_nil(b.closed_at),
               where: f.target_ref == ^article and f.community_id == ^community_id
             )
           ),
         %Model.Event{expected_routes: original_routes} = stored <-
           Repo.get_by(Model.Event,
             type: "post_first_visible",
             business_key: Jason.encode!([fact.occurrence_ref])
           ),
         {:ok, root} <- CMS.Articles.PostPublicationJoint.verify_source(stored),
         true <-
           lifecycle.state == :published and lifecycle.version > fact.article_lifecycle_version,
         {:ok, :within_deadline} <- deadline(root, lifecycle.changed_at) do
      payload = %{
        source_event_id: root.id,
        restore_ref: operation_ref,
        lifecycle_version: lifecycle.version,
        cursor: "first"
      }

      with {:ok, recovery} <- persist(registry, payload, lifecycle.changed_at, root.id),
           {:ok, _} <- Subs.register_topic_recovery(registry, recovery, original_routes) do
        {:ok, recovery}
      end
    else
      {:error, :event_hub_disabled} ->
        {:ok, :disabled}

      {:error, :invalid_source} ->
        {:ok, :missing_source}

      {:error, reason}
      when reason in [:post_recovery_deadline_unverified, :post_recovery_expired] ->
        {:ok, reason}

      nil ->
        {:ok, :missing_source}

      false ->
        {:ok, :unavailable}

      {:error, _} = error ->
        error
    end
  end

  def register(_, _, _, _), do: {:ok, :outside}

  @doc "已领取的恢复页确认原条件，单项工作独立复核并投影。"
  def run(event) do
    with {:ok, registry} <- EventHub.live_registry(:post_subscriptions),
         true <- Repo.in_transaction?(),
         {:ok, _} <- execute(registry, event) do
      {:ok, :completed}
    else
      {:error, :post_recovery_expired = reason} -> {:error, {:failed, reason}}
      false -> {:error, {:failed, :post_recovery_conflict}}
      {:error, reason} -> {:error, {:retry, reason}}
    end
  end

  defp execute(registry, %{type: :subs_post_restored, payload: payload} = event) do
    with {:ok, root, fact, domain} <- recover_source(registry, event),
         {:ok, page} <-
           Subs.claim_post_page_in_transaction(
             registry,
             fact,
             domain,
             root.id,
             after_id(payload.cursor)
           ),
         {:ok, _} <- enqueue_matches(registry, event, page.matches),
         {:ok, _} <- continue(registry, event, page.next) do
      deadline(root, DateTime.utc_now(:second))
    end
  end

  defp execute(registry, %{type: :subs_post_recovery_match, payload: payload} = event) do
    with {:ok, page} <- EventHub.source_event(registry, payload.page_id, :subs_post_restored, 1),
         true <- event.meta == match_meta(page, payload.match_ref),
         {:ok, root, fact, domain} <- recover_source(registry, page),
         %Subs.Model.Match{authorization_type: :public_post, source_event_id: source_id} = match <-
           Repo.get(Subs.Model.Match, payload.match_ref),
         true <- source_id == root.id,
         {:ok, _} <- recover_match(registry, match, fact, domain) do
      deadline(root, DateTime.utc_now(:second))
    else
      %Subs.Model.Match{} -> {:error, :post_recovery_conflict}
      nil -> {:error, :post_recovery_source_unverified}
      other -> other
    end
  end

  defp recover_match(%{post_topics: true}, match, fact, domain) do
    Subs.recover_topic_match_in_transaction(fact, domain, match)
  end

  defp recover_match(_, match, fact, domain) do
    Subs.recover_publication_match_in_transaction(match, fact, domain)
  end

  @doc "在领取事务内核验真实恢复、原 P1 及原规则域。"
  def recover_source(registry, event), do: recover_source(registry, event, :publication)

  @doc "话题恢复在原恢复版本与截止内，交给话题模块核验完整选版链。"
  def recover_topic_source(registry, event), do: recover_source(registry, event, :topic)

  defp recover_source(registry, %{type: :subs_post_restored, payload: payload} = event, mode) do
    with true <- Repo.in_transaction?(),
         true <- event.meta.operation_ref == payload.restore_ref,
         true <- event.meta.suboperation_ref == to_string(payload.cursor),
         {:ok, root} <-
           EventHub.source_event(registry, payload.source_event_id, :post_first_visible, 1),
         {:ok, :linked} <- verify_parent(registry, event, root),
         {:ok, %{fact: fact} = evidence} <- PostPublicationScan.locked_evidence(root),
         {:ok, :current} <- current(evidence, event, mode),
         {:ok, domain} <- fetch_domain(evidence),
         {:ok, :within_deadline} <- deadline(root, DateTime.utc_now(:second)) do
      {:ok, root, fact, domain}
    end
  end

  defp verify_parent(_, %{payload: %{cursor: "first"}, meta: %{causation_id: parent}}, %{
         id: parent
       }) do
    {:ok, :linked}
  end

  defp verify_parent(registry, %{payload: %{cursor: cursor} = payload, meta: meta}, _)
       when is_integer(cursor) and cursor > 0 do
    fields = [:source_event_id, :restore_ref, :lifecycle_version]

    with {:ok, previous} <-
           EventHub.source_event(registry, meta.causation_id, :subs_post_restored, 1),
         true <- Map.take(previous.payload, fields) == Map.take(payload, fields),
         true <- after_id(previous.payload.cursor) < cursor,
         true <- previous.meta.occurred_at == meta.occurred_at do
      {:ok, :linked}
    else
      _ -> {:error, :post_recovery_source_unverified}
    end
  end

  defp verify_parent(_, _, _), do: {:error, :post_recovery_source_unverified}

  defp after_id("first"), do: 0
  defp after_id(cursor), do: cursor

  defp current(%{status: :terminated}, _, _), do: {:ok, :stale}

  defp current(
         %{
           fact: fact,
           status: status,
           community_lifecycle_version: community_version,
           current_selection_ref: selection_ref
         },
         event,
         mode
       ) do
    version = event.payload.lifecycle_version

    case Repo.get_by(ArticleLifecycle, article_id: fact.target_ref) do
      %{version: current} when current > version ->
        {:ok, :stale}

      %{version: ^version, changed_at: changed_at}
      when status == :public and community_version == fact.community_lifecycle_version and
             changed_at == event.meta.occurred_at and
             (selection_ref == fact.selection_ref or (mode == :topic and is_binary(selection_ref))) ->
        {:ok, :current}

      _ ->
        {:error, :post_recovery_source_unverified}
    end
  end

  @doc "使用原 P1 冻结的截止核对当前 UTC 时间。"
  def within_deadline(root), do: deadline(root, DateTime.utc_now(:second))

  defp deadline(%{payload: %{recovery_deadline: cutoff}, meta: %{occurred_at: original}}, time)
       when is_integer(cutoff) do
    cond do
      cutoff <= DateTime.to_unix(original) or DateTime.compare(time, original) == :lt ->
        {:error, :post_recovery_deadline_unverified}

      DateTime.to_unix(time) >= cutoff ->
        {:error, :post_recovery_expired}

      true ->
        {:ok, :within_deadline}
    end
  end

  defp deadline(_, _), do: {:error, :post_recovery_deadline_unverified}

  defp fetch_domain(%{domain: {:ok, domains}, fact: fact}) do
    case Map.fetch(domains, fact.community_ref) do
      {:ok, _} = result -> result
      :error -> {:error, :post_recovery_source_unverified}
    end
  end

  defp fetch_domain(_), do: {:error, :post_recovery_source_unverified}

  defp enqueue_matches(registry, page, matches) do
    Enum.reduce_while(matches, {:ok, :registered}, fn match, result ->
      payload = %{page_id: page.id, match_ref: match.match_ref}
      meta = match_meta(page, match.match_ref)

      case EventHub.persist(registry, :subs_post_recovery_match, 1, payload, meta) do
        {:ok, _} -> {:cont, result}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp match_meta(page, match_ref) do
    %Meta{
      operation_ref: page.meta.operation_ref,
      occurred_at: page.meta.occurred_at,
      causation_id: page.id,
      suboperation_ref: match_ref
    }
  end

  defp continue(_, _, nil), do: {:ok, :finished}

  defp continue(registry, event, cursor) do
    persist(registry, %{event.payload | cursor: cursor}, event.meta.occurred_at, event.id)
  end

  defp persist(registry, payload, time, parent_id) do
    meta = %Meta{
      operation_ref: payload.restore_ref,
      occurred_at: time,
      causation_id: parent_id,
      suboperation_ref: to_string(payload.cursor)
    }

    EventHub.persist(registry, :subs_post_restored, 1, payload, meta)
  end
end
