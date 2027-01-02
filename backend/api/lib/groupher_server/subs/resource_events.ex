defmodule GroupherServer.Subs.ResourceEvents do
  @moduledoc """
  在受控装配中处理原评论首次可见和真实解答变化，按原条件逐页登记 Match。

      CMS 原发生 -> 原边界 -> 条件页 -> 站内依据
  """
  use GroupherServer.EventHub, key: :isolated_subs_resource, isolated: true

  import Ecto.Query

  alias GroupherServer.{CMS, EventHub, Repo, Subs}
  alias Subs.Model.{Condition, ConditionChannel, Match, RuleDomain, Subscription}

  @scope [
    :origin_ref,
    :community_ref,
    :target_ref,
    :scope_ref,
    :boundary,
    :generation,
    :enabled_from
  ]

  event(:subs_post_resource_scan,
    optional: [:private_boundary],
    required: @scope ++ [:cursor],
    identity: [:origin_ref, :cursor],
    compare: (@scope -- [:origin_ref]) ++ [:private_boundary],
    validator: :valid_scan?,
    require_suboperation: true
  )

  event(:subs_post_solution_scan,
    optional: [:private_boundary],
    required: @scope ++ [:cursor, :actor_id, :comment_id, :comment_ref, :action],
    identity: [:origin_ref, :cursor],
    compare:
      (@scope -- [:origin_ref]) ++
        [:actor_id, :comment_id, :comment_ref, :action, :private_boundary],
    validator: :valid_solution?,
    require_suboperation: true
  )

  event(:subs_reference_scan,
    optional: [:private_boundary],
    required:
      @scope ++ [:cursor, :source_ref, :source_scope, :snapshot_ref, :actor_id, :occurrence_type],
    identity: [:origin_ref, :cursor],
    compare:
      (@scope -- [:origin_ref]) ++
        [
          :source_ref,
          :source_scope,
          :snapshot_ref,
          :actor_id,
          :occurrence_type,
          :private_boundary
        ],
    validator: :valid_reference?,
    require_suboperation: true
  )

  event(:subs_doc_release_scan,
    optional: [:private_boundary],
    required: @scope ++ [:cursor, :release_id, :actor_id, :snapshot_ref],
    identity: [:release_id, :scope_ref, :cursor],
    compare: (@scope -- [:scope_ref]) ++ [:actor_id, :snapshot_ref, :private_boundary],
    validator: :valid_doc?,
    require_suboperation: true
  )

  event(:subs_ticket_scan,
    required: @scope ++ [:cursor, :actor_id, :action, :activity_ref, :sequence],
    optional: [:private_boundary],
    identity: [:origin_ref, :cursor],
    compare:
      (@scope -- [:origin_ref]) ++
        [:actor_id, :action, :activity_ref, :sequence, :private_boundary],
    validator: :valid_ticket?,
    require_suboperation: true
  )

  event(:subs_post_resource_matched,
    required: [:match_ref, :source_ref],
    identity: [:match_ref],
    compare: [:source_ref],
    validator: :valid_match?,
    require_suboperation: true
  )

  listen([
    :subs_post_resource_scan,
    :subs_post_solution_scan,
    :subs_ticket_scan,
    :subs_doc_release_scan,
    :subs_reference_scan,
    :subs_post_resource_matched
  ])

  @doc "读取受控资源监听装配，原发生仍由 CMS 维护。"
  def registry! do
    case EventHub.live_registry(:post_subscriptions) do
      {:ok, registry} -> registry
      {:error, :event_hub_disabled} -> closed_registry!()
    end
  end

  if Application.compile_env(:groupher_server, :env) == :test do
    defp closed_registry! do
      EventHub.assemble_fixture!(
        [__MODULE__],
        [isolated_subs_resource: :runner],
        [],
        [],
        %{instance: "meh-08", build: "resource-v1"}
      )
    end
  else
    defp closed_registry!, do: raise(ArgumentError, "Post subscription delivery is disabled")
  end

  @doc "新引用实例只冻结一次，连续编辑不生成新发生。"
  def register_reference(edge, instance, selection, actor_id, domain) do
    payload =
      scope(edge.id, instance, domain)
      |> Map.merge(%{
        source_ref: edge.source_article_id,
        source_scope: selection.binding_ref,
        occurrence_type: selection.occurrence_type,
        snapshot_ref: edge.snapshot_id,
        actor_id: actor_id
      })

    meta = %EventHub.Meta{
      operation_ref: selection.operation_ref,
      occurred_at: edge.first_seen_at,
      suboperation_ref: edge.id
    }

    payload =
      case Map.get(domain, :private_boundary) do
        nil -> payload
        boundary -> Map.put(payload, :private_boundary, boundary)
      end

    EventHub.persist(registry!(), :subs_reference_scan, 1, payload, meta)
  end

  @doc false
  def valid_reference?(payload) do
    valid_scan?(payload) and uuid?(payload.source_ref) and uuid?(payload.snapshot_ref) and
      is_integer(payload.actor_id) and payload.actor_id > 0 and
      is_integer(payload.source_scope) and payload.source_scope > 0 and
      payload.occurrence_type in ["publication", "edit"]
  end

  @doc "每个已封存的 Doc 发布成员只登记一次原发生。"
  def register_doc(release, member, instance, domain, operation) do
    with {:ok, [event]} <- register_docs(release, [{member, instance}], domain, operation) do
      {:ok, event}
    end
  end

  def register_docs(_, [], _, _), do: {:ok, []}

  def register_docs(release, members, domain, operation) do
    with true <-
           Enum.all?(members, fn {_, instance} ->
             instance.community_id == release.community_id
           end),
         {:ok, boundary} <- CMS.private_membership_boundary_in_transaction(release.community_id),
         true <- boundary == Map.get(domain, :private_boundary) do
      rows =
        Enum.map(members, fn {member, instance} ->
          doc_fact(release, member, instance, domain, operation, boundary)
        end)

      EventHub.batch_persist(registry!(), :subs_doc_release_scan, 1, rows)
    else
      false -> {:error, :private_membership_unverified}
      {:error, _} = error -> error
    end
  end

  defp doc_fact(release, member, instance, domain, operation, boundary) do
    payload =
      scope(member.snapshot_id, instance, domain)
      |> Map.merge(%{
        release_id: release.id,
        actor_id: release.published_by_id,
        snapshot_ref: member.snapshot_id
      })

    meta = %EventHub.Meta{
      operation_ref: operation,
      occurred_at: release.published_at,
      suboperation_ref: "#{instance.id}:first"
    }

    payload = if boundary, do: Map.put(payload, :private_boundary, boundary), else: payload
    {payload, meta}
  end

  @doc false
  def valid_doc?(payload) do
    valid_scan?(payload) and payload.snapshot_ref == payload.origin_ref and
      is_integer(payload.release_id) and payload.release_id > 0 and
      is_integer(payload.actor_id) and payload.actor_id > 0 and valid_private_boundary?(payload)
  end

  @doc "同一 Ticket 活动在真实业务事务中冻结一次规则边界。"
  def register_ticket(original, instance, operation) do
    if Subs.Config.resource_enabled?() do
      with {:ok, boundary} <-
             CMS.private_membership_boundary_in_transaction(instance.community_id),
           {:ok, domains} <- Subs.Query.available_boundaries([instance.community_ref]) do
        case domains[instance.community_ref] do
          %{post_enabled_from_boundary: start} = domain when is_integer(start) ->
            payload =
              scope(original.occurrence_ref, instance, domain)
              |> Map.merge(Map.take(original, [:actor_id, :action, :activity_ref, :sequence]))

            payload =
              if boundary, do: Map.put(payload, :private_boundary, boundary), else: payload

            scan(
              :subs_ticket_scan,
              payload,
              %{operation_ref: operation, occurred_at: original.occurred_at},
              nil
            )

          _ ->
            {:ok, :disabled}
        end
      end
    else
      {:ok, :disabled}
    end
  end

  @doc false
  def valid_ticket?(payload) do
    valid_scan?(payload) and valid_private_boundary?(payload) and uuid?(payload.activity_ref) and
      is_integer(payload.actor_id) and payload.actor_id > 0 and
      is_integer(payload.sequence) and payload.sequence > 0 and
      payload.action in ["published", "work_status_changed", "ticket_update"]
  end

  @doc "首次可见事务内只登记一个范围扫描，原评论身份与域边界不可替换。"
  def register(%EventHub.Event{type: :post_comment_opened} = source, instance, domain) do
    payload = scope(source.id, instance, domain)

    with {:ok, boundary} <- CMS.private_membership_boundary_in_transaction(instance.community_id) do
      payload = if boundary, do: Map.put(payload, :private_boundary, boundary), else: payload
      scan(:subs_post_resource_scan, payload, source.meta, source.id)
    end
  end

  @doc "原解答 Activity 是业务发生，扫描保留原操作和原作者。"
  def register_solution(log, instance, domain, actor_id, comment_id) do
    payload =
      Map.merge(scope(log.event_ref, instance, domain), %{
        actor_id: actor_id,
        comment_id: comment_id,
        comment_ref: log.target_ref,
        action: Atom.to_string(log.action)
      })

    with {:ok, boundary} <- CMS.private_membership_boundary_in_transaction(instance.community_id) do
      payload = if boundary, do: Map.put(payload, :private_boundary, boundary), else: payload
      scan(:subs_post_solution_scan, payload, log, nil)
    end
  end

  defp scope(origin_ref, instance, domain) do
    %{
      origin_ref: origin_ref,
      community_ref: instance.community_ref,
      target_ref: instance.article_id,
      scope_ref: instance.id,
      boundary: domain.boundary,
      generation: domain.post_generation,
      enabled_from: domain.post_enabled_from_boundary,
      cursor: "first"
    }
  end

  @doc false
  def valid_solution?(payload) do
    is_integer(payload.actor_id) and payload.actor_id > 0 and
      is_integer(payload.comment_id) and payload.comment_id > 0 and
      is_binary(payload.comment_ref) and payload.comment_ref != "" and
      payload.action in ["solution_accepted", "solution_replaced", "solution_revoked"] and
      valid_scan?(payload) and
      valid_private_boundary?(payload)
  end

  defp valid_private_boundary?(payload) do
    not Map.has_key?(payload, :private_boundary) or
      (is_integer(payload.private_boundary) and payload.private_boundary > 0)
  end

  @doc false
  def valid_scan?(payload) do
    uuid?(payload.origin_ref) and uuid?(payload.target_ref) and
      is_binary(payload.community_ref) and String.trim(payload.community_ref) != "" and
      is_integer(payload.scope_ref) and payload.scope_ref > 0 and
      is_integer(payload.generation) and payload.generation > 0 and
      is_integer(payload.enabled_from) and payload.enabled_from >= 0 and
      is_integer(payload.boundary) and payload.boundary >= payload.enabled_from and
      match?({:ok, _}, cursor(payload.cursor)) and valid_private_boundary?(payload)
  end

  @doc false
  def valid_match?(payload), do: uuid?(payload.match_ref) and uuid?(payload.source_ref)

  defp uuid?(value), do: is_binary(value) and Ecto.UUID.cast(value) == {:ok, value}

  defp cursor("first"), do: {:ok, 0}

  defp cursor(text) when is_binary(text) do
    case Integer.parse(text) do
      {id, ""} when id > 0 ->
        if text == Integer.to_string(id), do: {:ok, id}, else: {:error, :invalid_cursor}

      _ ->
        {:error, :invalid_cursor}
    end
  end

  defp cursor(_), do: {:error, :invalid_cursor}

  @doc false
  @impl true
  def handle(event, _) do
    if Subs.Config.resource_enabled?() and Repo.in_transaction?() do
      case apply_event(event) do
        {:ok, _} ->
          {:ok, :completed}

        {:error, reason} when reason in [:match_conflict, :event_conflict, :invalid_source] ->
          {:error, {:failed, reason}}

        {:error, reason} ->
          {:error, {:retry, reason}}
      end
    else
      {:error, {:failed, :subs_disabled}}
    end
  end

  defp apply_event(%{type: :subs_doc_release_scan} = event) do
    with {:ok, source} <- original(event),
         {:ok, :current, fact, domain} <- Subs.DocRelease.locked(source),
         {:ok, after_id} <- cursor(event.payload.cursor),
         {:ok, next} <- Subs.Persist.ResourceMatches.claim_page(fact, domain, source.id, after_id) do
      if next do
        payload = %{event.payload | cursor: Integer.to_string(next)}

        meta = %{
          event.meta
          | suboperation_ref: "#{payload.scope_ref}:#{next}",
            causation_id: event.id
        }

        EventHub.persist(registry!(), event.type, 1, payload, meta)
      else
        {:ok, :finished}
      end
    else
      {:ok, :terminated, _, _} -> {:ok, :terminated}
      {:error, _} = error -> error
    end
  end

  defp apply_event(%{type: type} = event)
       when type in [:subs_ticket_scan, :subs_reference_scan] do
    with {:ok, source} <- original(event),
         {:ok, :current, fact, domain} <- locked_resource(source),
         {:ok, after_id} <- cursor(event.payload.cursor),
         {:ok, next} <- Subs.Persist.ResourceMatches.claim_page(fact, domain, source.id, after_id) do
      if next do
        scan(event.type, %{event.payload | cursor: Integer.to_string(next)}, event.meta, event.id)
      else
        {:ok, :finished}
      end
    else
      {:ok, :terminated, _, _} -> {:ok, :terminated}
      {:error, _} = error -> error
    end
  end

  defp apply_event(%{type: type} = event)
       when type in [:subs_post_resource_scan, :subs_post_solution_scan] do
    with {:ok, source} <- original(event),
         {:ok, :public, fact, domain} <- CMS.locked_post_resource_subscription(source),
         {:ok, after_id} <- cursor(event.payload.cursor),
         {:ok, next} <- Subs.Persist.ResourceMatches.claim_page(fact, domain, source.id, after_id) do
      if next do
        scan(type, %{event.payload | cursor: Integer.to_string(next)}, event.meta, event.id)
      else
        {:ok, :finished}
      end
    else
      {:ok, :closed, _, _} -> {:ok, :closed}
      {:ok, :hidden, _, _} -> {:error, :temporarily_hidden}
      {:error, _} = error -> error
    end
  end

  defp apply_event(%{type: :subs_post_resource_matched, payload: payload, meta: meta}) do
    with %Match{authorization_type: :public_post_resource} = match <-
           Repo.get(Match, payload.match_ref),
         true <- match.source_event_id == payload.source_ref and meta == match_meta(match),
         {:ok, _} <- deliver(match) do
      {:ok, :completed}
    else
      {:error, _} = error -> error
      _ -> {:error, :match_conflict}
    end
  end

  defp locked_resource(%{type: :subs_ticket_scan} = source) do
    Subs.TicketActivity.locked(source)
  end

  defp locked_resource(%{type: :subs_reference_scan} = source) do
    Subs.PostReference.locked(source)
  end

  defp original(%{payload: %{cursor: "first"}} = source), do: {:ok, source}

  defp original(%{type: :subs_doc_release_scan, payload: payload, meta: meta}) do
    key = Jason.encode!([payload.release_id, payload.scope_ref, "first"])

    with %EventHub.Model.Event{id: id} <-
           Repo.get_by(EventHub.Model.Event, type: "subs_doc_release_scan", business_key: key),
         {:ok, source} <- EventHub.source_event(registry!(), id, :subs_doc_release_scan, 1),
         true <- Map.delete(source.payload, :cursor) == Map.delete(payload, :cursor),
         true <-
           meta.operation_ref == source.meta.operation_ref and
             meta.occurred_at == source.meta.occurred_at,
         true <- meta.suboperation_ref == "#{payload.scope_ref}:#{payload.cursor}" do
      {:ok, source}
    else
      _ -> {:error, :resource_unverified}
    end
  end

  defp original(%{type: type, payload: payload, meta: meta}) do
    with {:ok, source} <- root(type, payload.origin_ref),
         true <- Map.delete(source.payload, :cursor) == Map.delete(payload, :cursor),
         true <-
           meta.operation_ref == source.meta.operation_ref and
             meta.occurred_at == source.meta.occurred_at and
             meta.suboperation_ref == payload.cursor do
      {:ok, source}
    else
      false -> {:error, :invalid_source}
      {:error, _} = error -> error
    end
  end

  defp root(type, origin_ref) do
    case Repo.get_by(EventHub.Model.Event,
           type: Atom.to_string(type),
           business_key: Jason.encode!([origin_ref, "first"])
         ) do
      nil -> {:error, :resource_unverified}
      event -> EventHub.source_event(registry!(), event.id, type, 1)
    end
  end

  @doc "原直接通知只合并本次评论、收件人及原范围已登记的订阅依据。"
  def evidence(data, meta) do
    if Subs.Config.resource_enabled?() and data.role == "comment" and
         data.occurrence_ref == Integer.to_string(data.comment_id) do
      query =
        from(m in Match,
          where: m.authorization_type == :public_post_resource and m.scope_ref == ^data.scope_ref,
          where: m.recipient_id == ^data.recipient_id and m.operation_ref == ^meta.operation_ref,
          where: m.resource_occurrence == ^data.occurrence_ref
        )

      case Repo.one(query) do
        nil -> {:ok, %{}}
        match -> evidence_for(match)
      end
    else
      {:ok, %{}}
    end
  end

  defp evidence_for(match) do
    with {:ok, _state, _fact, eligibility} <- verified(match) do
      {:ok, proof(match, eligibility)}
    end
  end

  @doc "按连续区间给出本次订阅的站内依据。"
  def proof(match, eligibility) do
    eligible = eligibility == :eligible

    reason = %{
      role: :proven,
      authorized: eligible,
      revoked: not eligible,
      inbox: if(eligible, do: {match.channel_generation, match.channel_generation}),
      email: Subs.EmailAuthorization.channel(match, eligible)
    }

    %{{:subscription, match.match_ref} => reason}
  end

  @doc "原命中、原来源和范围权限均在同一事务核验。"
  def deliver(%Match{condition_option_type: :post_reference} = match) do
    with {:ok, _, _, _} <- verified(match),
         {:ok, source} <-
           EventHub.source_event(registry!(), match.source_event_id, :subs_reference_scan, 1) do
      CMS.reconcile_reference_subscription_in_transaction(source, match.recipient_id)
    end
  end

  def deliver(%Match{condition_option_type: :doc_release} = match) do
    with {:ok, _, _, _} <- verified(match),
         {:ok, source} <-
           EventHub.source_event(registry!(), match.source_event_id, :subs_doc_release_scan, 1) do
      CMS.reconcile_doc_subscription_in_transaction(source, match.recipient_id)
    end
  end

  def deliver(%Match{condition_option_type: :ticket_activity} = match) do
    with {:ok, _, _, _} <- verified(match),
         {:ok, source} <-
           EventHub.source_event(registry!(), match.source_event_id, :subs_ticket_scan, 1) do
      CMS.reconcile_ticket_subscription_in_transaction(source, match.recipient_id)
    end
  end

  def deliver(%Match{authorization_type: :public_post_resource} = match) do
    with {:ok, state, fact, eligibility} <- verified(match) do
      CMS.reconcile_post_resource_subscription(fact, match, state, eligibility)
    end
  end

  def deliver(%Match{}), do: {:error, :match_conflict}

  @doc "邮件发送前复核原资源发生、绑定及当前资格。"
  def delivery_eligibility(match) do
    case verified(match) do
      {:ok, :public, _, eligibility} -> {:ok, eligibility}
      {:error, _} = error -> error
      _ -> {:error, :resource_unverified}
    end
  end

  defp verified(%Match{condition_option_type: :post_reference} = match) do
    Subs.PostReference.verify(match)
  end

  defp verified(%Match{condition_option_type: :doc_release} = match) do
    Subs.DocRelease.verify(match)
  end

  defp verified(%Match{condition_option_type: :ticket_activity} = match) do
    Subs.TicketActivity.verify(match)
  end

  defp verified(match) do
    type =
      if String.starts_with?(match.resource_occurrence, "solution:"),
        do: :subs_post_solution_scan,
        else: :subs_post_resource_scan

    with {:ok, source} <- EventHub.source_event(registry!(), match.source_event_id, type, 1),
         {:ok, state, fact, domain} <- CMS.locked_post_resource_subscription(source),
         {:ok, eligibility} <- Subs.Persist.ResourceMatches.verify(match, fact, domain) do
      {:ok, state, fact, eligibility}
    end
  end

  @doc "在取得站内收件人锁前批量复核原解答 Match。缺来源或错收件人则拒绝整批。"
  def verify_solutions(recipient, refs)
      when is_integer(recipient) and recipient > 0 and is_list(refs) and length(refs) in 1..100 do
    if Subs.Config.resource_enabled?() and Repo.in_transaction?() and
         Enum.all?(refs, &uuid?/1) and Enum.uniq(refs) == refs do
      rows =
        Repo.all(
          from(m in Match,
            where: m.match_ref in ^refs and m.recipient_id == ^recipient,
            where: m.authorization_type == :public_post_resource,
            where: m.condition_option_type == :post_solution,
            order_by: [m.community_ref, m.target_ref, m.scope_ref, m.match_ref]
          )
        )

      if length(rows) == length(refs) do
        verify_solution_rows(rows)
      else
        {:error, :resource_unverified}
      end
    else
      {:error, :resource_unverified}
    end
  end

  def verify_solutions(_, _), do: {:error, :resource_unverified}

  defp verify_solution_rows(rows) do
    Enum.reduce_while(rows, {:ok, %{}}, fn match, {:ok, acc} ->
      case verified(match) do
        {:ok, state, %{option_type: :post_solution} = fact, eligibility} ->
          proof = %{state: state, eligibility: eligibility, fact: fact, match: match}
          {:cont, {:ok, Map.put(acc, match.match_ref, proof)}}

        _ ->
          {:halt, {:error, :resource_unverified}}
      end
    end)
  end

  @doc "按原选版冻结的 Match 逐项复核，不能用当前选项补造理由。"
  def doc_evidence(snapshot_id, scope_ref, recipient_id) do
    resource_evidence(:doc_release, :occurrence_ref, snapshot_id, scope_ref, recipient_id)
  end

  @doc "按原活动及绑定取回同一收件人的 Ticket 订阅理由。"
  def ticket_evidence(occurrence_ref, scope_ref, recipient_id) do
    resource_evidence(
      :ticket_activity,
      :resource_occurrence,
      occurrence_ref,
      scope_ref,
      recipient_id
    )
  end

  @doc "同一来源操作下按原引用实例合并全部独立订阅理由。"
  def reference_evidence(operation_ref, source_scope, recipient_id) do
    if Repo.in_transaction?() do
      matches =
        Repo.all(
          from(m in Match,
            join: e in EventHub.Model.Event,
            on: e.id == m.source_event_id,
            where:
              m.condition_option_type == :post_reference and m.operation_ref == ^operation_ref,
            where: m.recipient_id == ^recipient_id and e.type == "subs_reference_scan",
            where: fragment("? ->> 'source_scope' = ?", e.payload, ^to_string(source_scope)),
            order_by: m.scope_ref
          )
        )

      collect_evidence(matches)
    else
      {:error, :transaction_required}
    end
  end

  defp resource_evidence(option, identity, ref, scope_ref, recipient_id) do
    if Repo.in_transaction?() do
      matches =
        Repo.all(
          from(m in Match,
            where: m.condition_option_type == ^option and field(m, ^identity) == ^ref,
            where: m.scope_ref == ^scope_ref and m.recipient_id == ^recipient_id
          )
        )

      collect_evidence(matches)
    else
      {:error, :transaction_required}
    end
  end

  defp collect_evidence(matches) do
    Enum.reduce_while(matches, {:ok, %{}}, fn match, {:ok, result} ->
      case evidence_for(match) do
        {:ok, proof} -> {:cont, {:ok, Map.merge(result, proof)}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  @doc "按来源绑定和原发表操作读取两端引用证明。"
  def verify_reference_reads(recipient, anchors) do
    verify_reads(recipient, anchors, :post_reference)
  end

  @doc "读取原 Doc 发布的订阅依据。"
  def verify_doc_reads(recipient, anchors), do: verify_reads(recipient, anchors, :doc_release)

  @doc "按本人原绑定和活动读取 Ticket 依据。"
  def verify_ticket_reads(recipient, anchors) do
    verify_reads(recipient, anchors, :ticket_activity)
  end

  @doc "读侧分别返回原条件资格与当前资源可见性，不获取 CMS 写锁。"
  def verify_solution_reads(recipient, anchors) do
    verify_reads(recipient, anchors, :post_solution)
  end

  @doc "批量复核顶层评论订阅的原发生和现行资格，无 CMS 写锁。"
  def verify_comment_reads(recipient, anchors) do
    verify_reads(recipient, anchors, :post_comment)
  end

  defp verify_reads(recipient, anchors, option)
       when is_integer(recipient) and recipient > 0 and is_list(anchors) and
              length(anchors) in 1..100 do
    with true <- Subs.Config.resource_enabled?() and Repo.in_transaction?(),
         true <- Enum.all?(anchors, &valid_read_anchor?(&1, option)),
         input = Map.new(anchors, &{&1.match_ref, &1}),
         true <- map_size(input) == length(anchors),
         rows = read_rows(recipient, Map.keys(input), option),
         true <- length(rows) == length(anchors),
         {:ok, proofs} <- resource_proofs(option, Enum.map(rows, &elem(&1, 0))) do
      read_results(rows, input, proofs)
    else
      _ -> {:error, :resource_unverified}
    end
  end

  defp verify_reads(_, _, _), do: {:error, :resource_unverified}

  defp resource_proofs(:post_reference, matches), do: Subs.PostReference.read_proofs(matches)
  defp resource_proofs(:doc_release, matches), do: Subs.DocRelease.read_proofs(matches)
  defp resource_proofs(:ticket_activity, matches), do: Subs.TicketActivity.read_proofs(matches)
  defp resource_proofs(:post_solution, matches), do: CMS.read_post_solution_proofs(matches)
  defp resource_proofs(:post_comment, matches), do: CMS.read_post_comment_proofs(matches)

  defp valid_read_anchor?(
         %{
           match_ref: match_ref,
           scope_ref: scope_ref,
           occurrence_ref: origin_ref,
           actor_id: actor_id,
           occurred_at: %DateTime{},
           generation: generation
         },
         option
       ) do
    uuid?(match_ref) and valid_occurrence?(origin_ref, option) and is_integer(scope_ref) and
      scope_ref > 0 and
      is_integer(actor_id) and actor_id > 0 and is_integer(generation) and generation > 0
  end

  defp valid_read_anchor?(_, _), do: false

  defp valid_occurrence?(ref, :post_reference), do: uuid?(ref)
  defp valid_occurrence?(ref, :doc_release), do: uuid?(ref)

  defp valid_occurrence?(ref, :ticket_activity) when is_binary(ref) do
    case String.split(ref, ":", parts: 2) do
      [kind, id] when kind in ["published", "work_status_changed", "ticket_update"] -> uuid?(id)
      _ -> false
    end
  end

  defp valid_occurrence?("solution:" <> ref, :post_solution), do: uuid?(ref)

  defp valid_occurrence?(ref, :post_comment) when is_binary(ref) do
    match?({:ok, id} when is_integer(id) and id > 0, cursor(ref))
  end

  defp valid_occurrence?(_, _), do: false

  defp read_rows(recipient, refs, option) do
    Repo.all(
      from(m in Match,
        join: s in Subscription,
        on:
          s.id == m.subscription_id and s.user_id == m.recipient_id and
            s.community_ref == m.community_ref,
        join: c in Condition,
        on:
          c.id == m.condition_id and c.subscription_id == s.id and c.option_type == ^option and
            c.community_ref == m.community_ref and c.resource_scope_ref == m.scope_ref and
            c.target_ref == m.target_ref,
        join: ch in ConditionChannel,
        on: ch.condition_id == c.id and ch.channel_type == :inbox,
        join: d in RuleDomain,
        on: d.community_ref == c.community_ref,
        where: m.match_ref in ^refs and m.recipient_id == ^recipient,
        where: m.authorization_type == :public_post_resource,
        where: m.condition_option_type == ^option,
        select:
          {m,
           is_nil(s.cancelled_at_boundary) and is_nil(c.ended_at_boundary) and
             c.active_period == m.active_period and c.active_from_boundary == m.condition_start and
             ch.generation == m.channel_generation and ch.enabled_from_boundary == m.channel_start and
             d.boundary >= m.rule_boundary and d.post_generation == m.post_generation and
             d.post_enabled_from_boundary == m.post_enabled_from_boundary and is_nil(d.retired_at)}
      )
    )
  end

  defp read_results(rows, input, proofs) do
    Enum.reduce_while(rows, {:ok, %{}}, fn {match, eligible}, {:ok, acc} ->
      anchor = Map.fetch!(input, match.match_ref)
      proof = Map.fetch!(proofs, match.match_ref)

      if anchor.scope_ref == Map.get(proof, :source_scope, match.scope_ref) and
           occurrence_matches?(match, anchor, proof) and
           anchor.actor_id == proof.actor_id and
           DateTime.compare(anchor.occurred_at, match.occurred_at) == :eq and
           anchor.generation == match.channel_generation do
        status = if eligible, do: :eligible, else: :terminated
        result = Map.put(proof, :eligibility, status)
        {:cont, {:ok, Map.put(acc, match.match_ref, result)}}
      else
        {:halt, {:error, :resource_unverified}}
      end
    end)
  end

  defp occurrence_matches?(%Match{condition_option_type: :post_reference} = match, anchor, proof) do
    ref =
      if proof.occurrence_type == :publication, do: match.selection_ref, else: match.operation_ref

    anchor.occurrence_ref == ref and Map.get(anchor, :occurrence_type) == proof.occurrence_type
  end

  defp occurrence_matches?(%Match{condition_option_type: :doc_release} = match, anchor, proof) do
    anchor.occurrence_ref == match.selection_ref and
      Map.get(anchor, :occurrence_type) == proof.occurrence_type
  end

  defp occurrence_matches?(match, anchor, _) do
    anchor.occurrence_ref == match.resource_occurrence
  end

  @doc "仅在本页事务中登记首次命中，重放复用同一条凭据。"
  def publish(%Match{authorization_type: :public_post_resource} = match) do
    payload = %{match_ref: match.match_ref, source_ref: match.source_event_id}
    EventHub.persist(registry!(), :subs_post_resource_matched, 1, payload, match_meta(match))
  end

  defp match_meta(match) do
    %EventHub.Meta{
      operation_ref: match.operation_ref,
      occurred_at: match.occurred_at,
      suboperation_ref: match.match_ref,
      causation_id: match.source_event_id
    }
  end

  defp scan(type, payload, meta, parent) do
    next = %EventHub.Meta{
      operation_ref: meta.operation_ref,
      occurred_at: meta.occurred_at,
      suboperation_ref: payload.cursor,
      causation_id: parent
    }

    EventHub.persist(registry!(), type, 1, payload, next)
  end
end
