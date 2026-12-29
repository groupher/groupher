defmodule GroupherServer.Messaging.NotificationStore do
  @moduledoc """
  MSG2.1 隔离验证已确认的站内事实。上游提供原始实例、收件人及授权证明。
  已证互动可附加订阅依据，整体撤销必须有终局证明。读回仅用于核对投影。

      confirmed facts -> recipient lock -> notice and membership -> unread summary
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Messaging, Repo, Subs}
  alias Accounts.Model.User
  alias Messaging.{Attribution, NoticeContract, NotificationScan}

  @prefix "messaging"
  @max_id 9_223_372_036_854_775_807
  @request_types NoticeContract.request_types()
  @actions NoticeContract.request_actions()
  @request_events NoticeContract.request_events()
  @activity_types NoticeContract.activity_types()
  @identity [:recipient_id, :scope_type, :scope_ref, :occurrence_type, :occurrence_ref]
  @scope [:recipient_id, :scope_type, :scope_ref]
  @article_occurrences [:publication, :edit, :tag]

  @test_build Application.compile_env(:groupher_server, :env) == :test

  @doc "在测试构建的现有来源事务中使用统一通知写入；其他环境拒绝隔离投影。"
  def reconcile_isolated_post_subscription_in_transaction(fact) do
    if @test_build and Repo.in_transaction?() do
      reconcile(fact)
    else
      {:error, :isolated_post_subscription_disabled}
    end
  end

  @doc "只在已核验的 Post 来源事务内撤销单条订阅依据。"
  def withdraw_isolated_post_subscription_in_transaction(fact, match_ref) do
    if Subs.publication_enabled?() and Repo.in_transaction?() do
      withdraw_subscription(fact, match_ref)
    else
      {:error, :isolated_post_subscription_disabled}
    end
  end

  @doc "解答变化仅在受控装配或资源联验、原授权事务和单个订阅实例下可用。"
  def record_solution_notice_in_transaction(
        %{
          scope: {:binding, _},
          source: {:resource_change, ref, evidence},
          target_ref: target,
          proof: proof,
          match_ref: match_ref
        } = event
      ) do
    if Subs.resource_enabled?() and Repo.in_transaction?() and
         solution_ref?(ref) and uuid?(target) and uuid?(match_ref) do
      original = %{event | source: {:resource_change, ref, %{}}}

      case {proof, evidence} do
        {:confirmed, %{{:subscription, ^match_ref} => %{email: nil}}}
        when map_size(evidence) == 1 ->
          reconcile_evidence(original, evidence, [:subscription])

        {:subscription_withdrawn, %{}} when map_size(evidence) == 0 ->
          withdraw_match(original, match_ref, Map.get(event, :history_visible))

        {:withdrawn, %{}} when map_size(evidence) == 0 ->
          withdraw_fact(original)

        {:hidden, %{}} when map_size(evidence) == 0 ->
          visibility(original)

        _ ->
          {:error, :invalid_fact}
      end
    else
      {:error, :invalid_fact}
    end
  end

  def record_solution_notice_in_transaction(_), do: {:error, :invalid_fact}

  defp solution_ref?("solution:" <> ref), do: uuid?(ref)
  defp solution_ref?(_), do: false

  defp uuid?(ref), do: is_binary(ref) and Ecto.UUID.cast(ref) == {:ok, ref}

  @doc "隔离事务内按原 Ticket 发生写入或终止单条站内展示。"
  def record_ticket_notice_in_transaction(%{source: {:ticket, _, _, _}} = fact) do
    if Repo.in_transaction?() do
      case fact.proof do
        :confirmed ->
          case create_batch([fact]) do
            {:ok, [status]} -> {:ok, status}
            {:error, _} = error -> error
          end

        :withdrawn ->
          withdraw(fact)

        _ ->
          {:error, :invalid_fact}
      end
    else
      {:error, :transaction_required}
    end
  end

  @doc "校验原创建证据，并在原事务内写入或终止对应关系实例。"
  def record_follow_fact_in_transaction(
        %{
          actor_id: actor,
          recipient_id: recipient,
          scope: {:none, 0},
          source: {:follow, relation_ref},
          occurred_at: %DateTime{} = time,
          proof: proof
        } = fact,
        %{
          actor: actor,
          recipient: recipient,
          relation_ref: relation_ref,
          created: created
        }
      )
      when proof in [:confirmed, :withdrawn] and is_integer(created) and actor != recipient do
    cond do
      not Repo.in_transaction?() ->
        {:error, :transaction_required}

      DateTime.to_unix(time, :microsecond) != created * 1_000_000 ->
        {:error, :identity_conflict}

      proof == :withdrawn ->
        withdraw(fact)

      true ->
        case create_batch([fact]) do
          {:ok, [status]} -> {:ok, status}
          {:error, reason} -> {:error, reason}
        end
    end
  end

  def record_follow_fact_in_transaction(_, _), do: {:error, :identity_conflict}

  @doc "按原输入顺序返回批内处理结果。缺少证明或收件人时整批拒绝。"
  def create_batch(events) when is_list(events) do
    with {:ok, facts} <- normalize_batch(events, :confirmed),
         true <- Enum.all?(facts, &(&1.reasons != [])),
         {:ok, results} <- persist(facts, &create_batch_locked/2) do
      {:ok, results}
    else
      false -> {:error, :invalid_fact}
      error -> error
    end
  end

  @doc "按原互动发生批量交接，先撤销再创建。只接受当前来源核验通过的完整批次。"
  def interaction_batch(events) when is_list(events) and length(events) <= 200 do
    with true <- Repo.in_transaction?(),
         true <- Enum.all?(events, &match?(%{proof: _}, &1)),
         {withdrawals, additions} = Enum.split_with(events, &(&1.proof == :withdrawn)),
         {:ok, removed} <- normalize_batch(withdrawals, :withdrawn),
         {:ok, added} <- normalize_batch(additions, :confirmed),
         true <- length(removed) + length(added) == length(events),
         true <- Enum.all?(removed ++ added, &interaction_fact?/1),
         {:ok, result} <-
           persist(removed ++ added, fn _, now ->
             withdraw_interactions(removed, now)
             create_batch_locked(added, now)
             :delivered
           end) do
      {:ok, result}
    else
      false -> {:error, :invalid_fact}
      {:error, _} = error -> error
    end
  end

  defp interaction_fact?(fact) do
    fact.occurrence_type == "interaction" and fact.actor_id != fact.recipient_id
  end

  defp withdraw_interactions([], _), do: :unchanged

  defp withdraw_interactions(facts, now) do
    distinct = Enum.uniq_by(facts, &key/1)

    attrs =
      for fact <- distinct do
        Map.take(fact, [:occurred_at | @identity])
        |> Map.put(:withdrawn_at, now)
        |> timestamps(now)
      end

    Repo.insert_all("notice_facts", attrs, prefix: @prefix, on_conflict: :nothing)
    existing = load_existing(distinct)

    affected =
      for fact <- facts, [row | _] = rows <- [Map.fetch!(existing, key(fact))] do
        verify_occurred_at(row, fact)
        if is_nil(row.withdrawn_at), do: verify_occurrence(rows, fact)
        {fact.recipient_id, row.notice_id, row.withdrawn_at}
      end

    active = Enum.uniq(for {recipient, id, nil} <- affected, do: {recipient, id})

    if active != [] do
      for recipient <- Enum.uniq(Enum.map(active, &elem(&1, 0))) do
        NotificationScan.invalidate(recipient, now)
      end

      retire_notices(Enum.map(active, &elem(&1, 1)), now)
    end
  end

  @doc "在收件人锁内验证管理员请求创建事实；旧事件重放不再投递。"
  def create_admin_request_notice(
        %{
          source: {:request, :community_admin, id, revision, :created, action},
          scope: {:community, community_id},
          recipient_id: recipient
        } = event
      ) do
    with {:ok, facts} <- normalize_batch([event], :confirmed) do
      persist(facts, fn locked, now ->
        case CMS.verify_community_admin_request_creation(
               id,
               community_id,
               revision,
               recipient,
               action
             ) do
          {:ok, :current} -> create_batch_locked(locked, now)
          {:ok, :superseded} -> [:replayed]
          {:error, reason} -> Repo.rollback(reason)
        end
      end)
    end
  end

  @doc "按原发生重算站内展示。Binding 首发只认领同一 P1，独立管理员发布仍走社区入口。"
  def reconcile(%{proof: :confirmed, source: {:comment, id, role, target, evidence}} = event) do
    reconcile_evidence(%{event | source: {:comment, id, role, target, %{}}}, evidence, [
      role,
      :mention,
      :subscription
    ])
  end

  def reconcile(%{proof: :confirmed, source: {:tag, id, evidence}} = event) do
    reconcile_evidence(%{event | source: {:tag, id, %{}}}, evidence, [:subscription])
  end

  def reconcile(%{proof: :confirmed, source: {type, id, evidence}, target_ref: target} = event)
      when type in @article_occurrences and is_binary(target) do
    reconcile_evidence(%{event | source: {type, id, %{}}}, evidence, [
      :mention,
      :subscription
    ])
  end

  def reconcile(_), do: {:error, :invalid_fact}

  @doc "仅重查已存在的首发展示时，禁止认领新通知或确认新理由。"
  def reconcile_post_projection(event, :continuous), do: reconcile(event)

  def reconcile_post_projection(
        %{proof: :confirmed, source: {:publication, id, evidence}} = event,
        :existing
      ) do
    reconcile_evidence(
      %{event | source: {:publication, id, %{}}},
      evidence,
      [:mention, :subscription],
      :existing
    )
  end

  @doc "同一 Ticket 发生只保留一条展示，各原理由独立撤销。"
  def reconcile_ticket_in_transaction(%{source: {:ticket, _, _, _}} = event, evidence) do
    reconcile_evidence(event, evidence, [:ticket, :subscription])
  end

  defp reconcile_evidence(event, evidence, types, mode \\ :continuous) do
    with true <- valid_evidence?(evidence),
         true <- Enum.all?(evidence, fn {{type, _}, _} -> type in types end),
         {:ok, [fact]} <- normalize_batch([event], :confirmed),
         true <- fact.recipient_id != fact.actor_id,
         true <- target_valid?(fact, event) do
      persist([fact], fn _, now -> reconcile_locked(fact, evidence, now, mode) end)
    else
      _ -> {:error, :invalid_fact}
    end
  end

  defp target_valid?(%{occurrence_type: type}, %{target_ref: ref})
       when type in ["publication", "edit", "tag", "resource_change", "ticket"] and is_binary(ref) do
    Ecto.UUID.cast(ref) == {:ok, ref}
  end

  defp target_valid?(%{occurrence_type: "comment"}, _), do: true
  defp target_valid?(_, _), do: false

  defp valid_evidence?(evidence) when is_map(evidence) and map_size(evidence) > 0 do
    Enum.all?(evidence, fn
      {{type, ref},
       %{role: role, authorized: authorized, revoked: revoked, inbox: inbox, email: email}}
      when role in [:proven, :unknown] and authorized in [true, false, :unknown] and
             is_boolean(revoked) ->
        valid_instance?(type, ref) and valid_channel?(inbox) and valid_channel?(email)

      _ ->
        false
    end)
  end

  defp valid_evidence?(_), do: false
  defp valid_channel?(nil), do: true

  defp valid_channel?({original, current}) do
    Enum.all?([original, current], &(is_nil(&1) or (is_integer(&1) and &1 > 0)))
  end

  defp valid_channel?(_), do: false

  defp valid_instance?(type, ref) do
    type in [:mention, :comment, :reply, :ticket, :subscription] and is_binary(ref) and
      byte_size(ref) <= 160 and Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_.\/:-]*\z/, ref) and
      String.downcase(ref) != "unknown" and
      (type != :mention or Ecto.UUID.cast(ref) == {:ok, ref})
  end

  defp reconcile_locked(fact, evidence, now, mode) do
    if mode == :continuous do
      attrs = timestamps(Map.take(fact, [:occurred_at | @identity]), now)
      Repo.insert_all("notice_facts", [attrs], prefix: @prefix, on_conflict: :nothing)
    end

    notice =
      Repo.one(
        from(n in "notice_facts",
          where: ^Map.to_list(key(fact)),
          select: %{id: n.id, occurred_at: n.occurred_at, withdrawn_at: n.withdrawn_at}
        ),
        prefix: @prefix
      )

    case notice do
      nil -> :unchanged
      notice -> reconcile_notice(fact, notice, evidence, now, mode)
    end
  end

  defp reconcile_notice(fact, notice, evidence, now, mode) do
    verify_occurred_at(notice, fact)

    if notice.withdrawn_at do
      :withdrawn
    else
      fact = Map.merge(fact, %{notice_id: notice.id, occurred_at: notice.occurred_at})
      if mode == :continuous and waiting?(notice.id), do: Repo.rollback(:recovery_required)
      current = interaction_member(fact)

      stored =
        Repo.all(
          from(r in "notice_reasons",
            where: r.notice_id == ^notice.id,
            select: %{
              id: r.id,
              type: r.type,
              ref: r.instance_ref,
              revoked: r.revoked_at,
              confirmed: r.confirmed_at,
              inbox_generation: r.inbox_generation,
              email_generation: r.email_generation,
              authorized: r.authorization_state
            }
          ),
          prefix: @prefix
        )

      history = interaction_history(current, stored)
      evidence = retain_history(stored, select_projection_evidence(stored, evidence, mode))
      display_evidence = preserve_read_reasons(evidence, stored, history.read)
      {:ok, decision} = Attribution.decide(display_evidence, history, :visible, false)
      if decision.inbox_pending, do: Repo.rollback(:unresolved)
      reasons_changed = record_reasons(fact, stored, evidence, decision.confirmed, now)

      case GroupherServer.Messaging.EmailQueue.refresh_in_transaction(
             notice.id,
             fact.recipient_id
           ) do
        {:ok, _} = result -> result
        {:error, reason} -> Repo.rollback(reason)
      end

      display = history_display(decision.display, history, evidence)
      hidden = temporarily_hidden?(stored, evidence, history.read)

      if current && (reasons_changed or presentation_changed?(current, display, hidden)) do
        NotificationScan.invalidate(fact.recipient_id, now)
      end

      if mode == :existing and is_nil(current) do
        :unchanged
      else
        present_interaction(fact, current, %{decision | display: display}, hidden, now)
      end
    end
  end

  defp select_projection_evidence(_, evidence, :continuous), do: evidence

  defp select_projection_evidence(stored, evidence, :existing) do
    Enum.reduce(stored, %{}, fn row, acc ->
      key = {String.to_existing_atom(row.type), row.ref}

      case Map.fetch(evidence, key) do
        {:ok, reason} when not is_nil(row.confirmed) -> Map.put(acc, key, reason)
        {:ok, reason} -> Map.put(acc, key, %{reason | authorized: false, inbox: nil, email: nil})
        :error -> acc
      end
    end)
  end

  defp waiting?(notice_id) do
    Repo.exists?(
      from(w in "notice_waits",
        where:
          w.notice_id == ^notice_id and w.channel == "inbox" and
            is_nil(w.reason_id)
      ),
      prefix: @prefix
    )
  end

  defp interaction_member(fact) do
    query =
      from(member in "message_members",
        as: :current,
        join: message in "messages",
        on: message.id == member.message_id,
        left_lateral_join: prior in subquery(original_group(:current)),
        on: message.shape == "single",
        left_join: original in "messages",
        on: original.id == prior.message_id,
        where: member.notice_id == ^fact.notice_id and member.active,
        select: %{
          member_id: member.id,
          id: message.id,
          shape: message.shape,
          stream: message.stream,
          read_at: message.read_at,
          unread: message.unread,
          visible: member.visible,
          actor_id: member.actor_id,
          group_type: coalesce(message.group_type, original.group_type),
          target_type: coalesce(message.target_type, original.target_type),
          target_ref: coalesce(message.target_ref, original.target_ref),
          read: member.generation <= message.read_through
        }
      )

    current = Repo.one(query, prefix: @prefix)

    if current &&
         (current.actor_id != fact.actor_id or
            (not is_nil(current.group_type) and
               Map.take(current, [:group_type, :target_type, :target_ref]) != fact.group)) do
      Repo.rollback(:identity_conflict)
    end

    current
  end

  # 原展示按首次入组定位，历史成员不能放大理由行。
  defp original_group(binding) do
    from(p in "message_members",
      where: p.notice_id == parent_as(^binding).notice_id and p.shape == "group",
      order_by: p.id,
      limit: 1,
      select: %{message_id: p.message_id}
    )
  end

  defp retain_history(stored, evidence) do
    Enum.reduce(stored, evidence, fn row, acc ->
      key = {String.to_existing_atom(row.type), row.ref}

      case Map.fetch(acc, key) do
        {:ok, reason} ->
          if row.confirmed && reason.inbox && elem(reason.inbox, 0) != row.inbox_generation do
            Repo.rollback(:identity_conflict)
          end

          reason = %{
            reason
            | revoked: reason.revoked or not is_nil(row.revoked),
              authorized: if(row.authorized == "allowed", do: reason.authorized, else: false),
              inbox: if(row.inbox_generation, do: reason.inbox),
              email: if(row.email_generation == generation(reason.email), do: reason.email)
          }

          Map.put(acc, key, reason)

        :error when not is_nil(row.revoked) ->
          Map.put(acc, key, %{
            role: :proven,
            authorized: false,
            revoked: true,
            inbox: nil,
            email: nil
          })

        :error ->
          Repo.rollback(:incomplete_evidence)
      end
    end)
  end

  # 退订只终止后续资格，已读订阅历史仍支撑原行，不能恢复任何投递资格。
  defp preserve_read_reasons(evidence, _, false), do: evidence

  defp preserve_read_reasons(evidence, stored, true) do
    Enum.reduce(stored, evidence, fn row, acc ->
      if row.type == "subscription" and row.confirmed do
        key = {:subscription, row.ref}

        case Map.fetch!(acc, key) do
          %{role: :proven, authorized: true} = reason ->
            Map.put(acc, key, %{reason | revoked: false, inbox: nil, email: nil})

          _ ->
            acc
        end
      else
        acc
      end
    end)
  end

  defp generation({generation, generation}), do: generation
  defp generation(_), do: nil

  defp read?(nil), do: false
  defp read?(current), do: current.read == true or not is_nil(current.read_at)

  defp interaction_history(current, stored) do
    confirmed =
      for row <- stored,
          row.confirmed,
          into: MapSet.new(),
          do: {String.to_existing_atom(row.type), row.ref}

    shape = if current, do: String.to_existing_atom(current.shape)
    read = read?(current)

    %{
      shape: shape,
      withdrawn: false,
      display: nil,
      read: read,
      confirmed: confirmed,
      pending: false,
      inbox_pending: false,
      email_pending: false,
      email: false,
      delta: %{mention: 0, notification: 0}
    }
  end

  defp record_reasons(fact, stored, evidence, confirmed, now) do
    existing = Map.new(stored, &{{String.to_existing_atom(&1.type), &1.ref}, &1})

    rows =
      for {{type, ref} = key, reason} <- evidence,
          not Map.has_key?(existing, key),
          reason.role == :proven and reason.authorized != :unknown do
        allowed = MapSet.member?(confirmed, key)

        timestamps(
          %{
            notice_id: fact.notice_id,
            type: to_string(type),
            instance_ref: ref,
            source_revision: 1,
            role_state: "proven",
            authorization_state:
              if(reason.authorized and not reason.revoked, do: "allowed", else: "denied"),
            confirmed_at: if(allowed, do: now),
            revoked_at: if(reason.revoked, do: now),
            inbox_generation: if(allowed, do: generation(reason.inbox)),
            email_generation:
              if(reason.authorized and not reason.revoked, do: generation(reason.email))
          },
          now
        )
      end

    Repo.insert_all("notice_reasons", rows, prefix: @prefix)
    revoked = for {key, row} <- existing, is_nil(row.revoked), evidence[key].revoked, do: row.id

    if revoked != [] do
      Repo.update_all(
        from(r in "notice_reasons", where: r.id in ^revoked),
        [set: [revoked_at: now, updated_at: now]],
        prefix: @prefix
      )
    end

    rows != [] or revoked != []
  end

  # 只有确认过的依据暂时失权时保留原成员。永久撤销仍关闭空组。
  defp temporarily_hidden?(stored, evidence, read) do
    Enum.any?(stored, fn row ->
      key = {String.to_existing_atom(row.type), row.ref}
      reason = Map.fetch!(evidence, key)
      historical = read and row.type == "subscription"
      row.confirmed != nil and (not reason.revoked or historical) and reason.authorized != true
    end)
  end

  defp history_display(
         {:single, :notification, :subscription} = display,
         %{shape: :group, read: true},
         evidence
       ) do
    active =
      Enum.any?(evidence, fn {{type, _}, reason} ->
        type == :subscription and not reason.revoked and reason.authorized == true
      end)

    if active, do: display, else: {:group, :notification, :history}
  end

  defp history_display(display, _, _), do: display

  defp presentation_changed?(current, nil, hidden) do
    current.visible or (current.shape == "group" and not hidden)
  end

  defp presentation_changed?(current, {shape, stream, _}, _) do
    not current.visible or current.shape != to_string(shape) or
      current.stream != to_string(stream)
  end

  defp present_interaction(fact, current, decision, hidden, now) do
    case decision.display do
      nil when hidden and not is_nil(current) ->
        set_member_visibility(fact, current, false, now)
        :withdrawn

      nil ->
        if current, do: remove_contribution(fact, current, now)
        :withdrawn

      {:group, :notification, :history} ->
        set_member_visibility(fact, current, true, now)
        :notification

      {:group, :notification, role} when role in [:reply, :comment] ->
        if fact.group.group_type != to_string(role), do: Repo.rollback(:identity_conflict)

        if current do
          set_member_visibility(fact, current, true, now)
        else
          write_fresh([fact], now)
        end

        :notification

      {_, stream, _} ->
        single_interaction(fact, current, to_string(stream), decision.read, now)
        stream
    end
  end

  defp set_member_visibility(fact, current, visible, now) do
    if current.visible != visible do
      Repo.update_all(
        from(m in "message_members", where: m.id == ^current.member_id),
        [set: [visible: visible, updated_at: now]],
        prefix: @prefix
      )

      refresh(fact.recipient_id, current.id, now)
    end
  end

  defp single_interaction(fact, %{shape: "single"} = current, stream, read, now) do
    if current.stream != stream or not current.visible do
      if current.unread, do: adjust_summary(fact.recipient_id, -1, now, current.stream)

      Repo.update_all(
        from(m in "message_members", where: m.id == ^current.member_id),
        [set: [visible: true, updated_at: now]],
        prefix: @prefix
      )

      update_row("messages", current.id,
        stream: stream,
        visible: true,
        unread: not read,
        activity_at: fact.occurred_at,
        updated_at: now
      )

      if not read, do: adjust_summary(fact.recipient_id, 1, now, stream)
    end
  end

  defp single_interaction(fact, current, stream, read, now) do
    if current do
      Repo.update_all(
        from(m in "message_members", where: m.id == ^current.member_id),
        [set: [active: false, visible: false, updated_at: now]],
        prefix: @prefix
      )

      refresh(fact.recipient_id, current.id, now)
    end

    message =
      Map.merge(Map.take(fact, @scope), %{
        shape: "single",
        stream: stream,
        visible: true,
        activity_at: fact.occurred_at,
        read_at: if(read, do: now),
        unread: not read,
        single_notice_id: fact.notice_id
      })

    {1, [%{id: id}]} =
      Repo.insert_all("messages", [timestamps(message, now)], prefix: @prefix, returning: [:id])

    Repo.insert_all("message_members", [member(fact, id, nil, now)], prefix: @prefix)
    if not read, do: adjust_summary(fact.recipient_id, 1, now, stream)
  end

  @doc "只撤销同一发生的整体事实。先撤后建也保留终局凭据。"
  def withdraw(%{source: {:comment, id, role, target, _}} = event) do
    withdraw_fact(%{event | source: {:comment, id, role, target, %{}}})
  end

  def withdraw(%{source: {type, id, _}} = event) when type in @article_occurrences do
    withdraw_fact(%{event | source: {type, id, %{}}})
  end

  def withdraw(event), do: withdraw_fact(event)

  defp withdraw_fact(event) do
    with {:ok, facts} <- normalize_batch([event], :withdrawn),
         {:ok, [result]} <- persist(facts, fn [fact], now -> [retire(fact, now)] end) do
      {:ok, result}
    end
  end

  @doc "重新验证同一发生的可见性。隐藏不改变成员代次、阅读进度或开放位置。"
  def visibility(%{proof: proof} = event) when proof in [:hidden, :visible] do
    event =
      case event do
        %{source: {:comment, id, role, target, _}} ->
          %{event | source: {:comment, id, role, target, %{}}}

        %{source: {type, id, _}} when type in @article_occurrences ->
          %{event | source: {type, id, %{}}}

        _ ->
          event
      end

    with {:ok, facts} <- normalize_batch([event], proof) do
      persist(facts, fn [fact], now ->
        case lookup(fact) do
          %{withdrawn_at: nil, notice_id: id, member_id: member_id} when not is_nil(member_id) ->
            if proof == :visible and not visible_basis?(id), do: Repo.rollback(:unavailable)
            NotificationScan.invalidate(fact.recipient_id, now)

            {1, [%{message_id: message_id}]} =
              Repo.update_all(
                from(m in "message_members",
                  where: m.notice_id == ^id and m.active,
                  select: %{message_id: m.message_id}
                ),
                [set: [visible: proof == :visible, updated_at: now]],
                prefix: @prefix
              )

            refresh(fact.recipient_id, message_id, now)
            proof

          _ ->
            :unavailable
        end
      end)
    end
  end

  defp visible_basis?(id) do
    query =
      from(r in "notice_reasons",
        join: member in "message_members",
        on: member.notice_id == r.notice_id and member.active,
        join: m in "messages",
        on: m.id == member.message_id,
        where:
          r.notice_id == ^id and r.type == "subscription" and not is_nil(r.confirmed_at) and
            (not is_nil(m.read_at) or member.generation <= m.read_through)
      )

    active_reason?(id) or Repo.exists?(query, prefix: @prefix)
  end

  defp active_reason?(id) do
    query =
      from(r in "notice_reasons",
        where:
          r.notice_id == ^id and is_nil(r.revoked_at) and
            not is_nil(r.confirmed_at) and r.authorization_state == "allowed"
      )

    Repo.exists?(query, prefix: @prefix)
  end

  @doc "原订阅依据先撤也保存终局。最后一份依据失效时同步撤下展示与未读。"
  def withdraw_subscription(%{source: {:comment, id, role, target, _}} = event, instance)
      when is_binary(instance) do
    withdraw_match(
      %{event | source: {:comment, id, role, target, %{}}},
      instance,
      Map.get(event, :history_visible)
    )
  end

  def withdraw_subscription(%{source: {type, id, _}} = event, instance)
      when type in @article_occurrences do
    withdraw_match(%{event | source: {type, id, %{}}}, instance)
  end

  def withdraw_subscription(_, _), do: {:error, :invalid_fact}

  defp withdraw_match(event, instance, history_visible \\ nil) do
    with true <- valid_instance?(:subscription, instance),
         {:ok, facts} <- normalize_batch([event], :subscription_withdrawn) do
      persist(facts, fn [fact], now ->
        case claim(fact, now, nil) do
          {:new, notice_id} ->
            revoke_subscription(fact, notice_id, instance, now)

          {:existing, %{withdrawn_at: nil, id: notice_id}} ->
            result = revoke_subscription(fact, notice_id, instance, now)
            project_subscription_history(fact, notice_id, history_visible, now)
            result

          {:existing, _} ->
            :withdrawn
        end
      end)
    else
      _ -> {:error, :invalid_fact}
    end
  end

  defp project_subscription_history(fact, notice_id, visible, now) when is_boolean(visible) do
    current = interaction_member(Map.put(fact, :notice_id, notice_id))

    if current && read?(current) && current.visible != visible do
      NotificationScan.invalidate(fact.recipient_id, now)
      set_member_visibility(fact, current, visible, now)
    end
  end

  defp project_subscription_history(_, _, _, _), do: nil

  defp revoke_subscription(fact, notice_id, instance, now) do
    terminal = %{
      notice_id: notice_id,
      type: "subscription",
      instance_ref: instance,
      source_revision: 1,
      role_state: "proven",
      authorization_state: "denied",
      revoked_at: now
    }

    {inserted, _} =
      Repo.insert_all("notice_reasons", [timestamps(terminal, now)],
        prefix: @prefix,
        on_conflict: :nothing
      )

    query =
      from(r in "notice_reasons",
        where:
          r.notice_id == ^notice_id and
            r.type == "subscription" and r.instance_ref == ^instance and is_nil(r.revoked_at)
      )

    {updated, _} =
      Repo.update_all(query, [set: [revoked_at: now, updated_at: now]], prefix: @prefix)

    if inserted + updated > 0, do: NotificationScan.invalidate(fact.recipient_id, now)

    cond do
      inserted + updated == 0 ->
        :unchanged

      active_reason?(notice_id) ->
        :withdrawn

      true ->
        current = interaction_member(Map.put(fact, :notice_id, notice_id))
        if current && not read?(current), do: remove_contribution(fact, current, now)
        :withdrawn
    end
  end

  defp remove_contribution(fact, %{shape: "group"} = current, now) do
    Repo.update_all(
      from(m in "message_members", where: m.id == ^current.member_id),
      [set: [active: false, visible: false, withdrawn_at: now, updated_at: now]],
      prefix: @prefix
    )

    refresh(fact.recipient_id, current.id, now)
  end

  defp remove_contribution(fact, current, now) do
    set_member_visibility(fact, current, false, now)
  end

  defp lookup(fact) do
    case Map.get(load_existing([fact]), key(fact)) do
      nil ->
        nil

      rows ->
        verify_occurrence(rows, fact)
        hd(rows)
    end
  end

  @doc "按收件人读取隔离投影。正式列表还需当前授权及失效校验。"
  def page(recipient_id, limit, stream \\ "notification")
      when limit in 1..100 and stream in ["mention", "notification"] do
    {:ok, rows} = projected_page(recipient_id, limit, stream, nil)
    {:ok, Enum.map(rows, &Map.delete(&1, :boundary))}
  end

  @doc "内部读取已追平投影及可见代次上界。调用方负责在响应前将上界封装为阅读引用。"
  def projected_page(recipient_id, limit, stream, anchor)
      when limit in 1..101 and stream in ["mention", "notification"] do
    {:ok, rows} = projected_rows(recipient_id, limit, stream, anchor)
    stats = member_stats(Enum.map(rows, & &1.id))

    {:ok,
     Enum.map(rows, fn row ->
       {count, boundary} = Map.fetch!(stats, row.id)
       Map.merge(row, %{actor_count: if(row.shape == "group", do: count), boundary: boundary})
     end)}
  end

  @doc "隔离读侧仅取候选展示，授权通过后再计算人数。"
  def projected_rows(recipient_id, limit, stream, anchor) when limit in 1..101 do
    query =
      from(m in "messages",
        as: :message,
        where: m.recipient_id == ^recipient_id and m.stream == ^stream and m.visible,
        where:
          exists(
            from(member in "message_members",
              select: 1,
              where:
                member.message_id == parent_as(:message).id and member.active and member.visible
            )
          ),
        order_by: [desc: m.activity_at, desc: m.id],
        limit: ^limit,
        select: %{
          id: m.id,
          shape: m.shape,
          activity_at: m.activity_at,
          unread: m.unread,
          group_type: m.group_type,
          target_ref: m.target_ref,
          notice_id: m.single_notice_id
        }
      )

    {:ok, Repo.all(after_anchor(query, anchor), prefix: @prefix)}
  end

  defp after_anchor(query, nil), do: query

  defp after_anchor(query, {time, id}) do
    from(m in query, where: m.activity_at < ^time or (m.activity_at == ^time and m.id < ^id))
  end

  # 仅用于隔离小样本的精确对照。大组的增量投影和实时授权在 MSG3 联验。
  defp member_stats([]), do: %{}

  defp member_stats(ids) do
    query =
      from(member in "message_members",
        join: message in "messages",
        on: message.id == member.message_id,
        where: member.message_id in ^ids and member.active and member.visible,
        group_by: member.message_id,
        select:
          {member.message_id,
           {filter(
              count(member.actor_id, :distinct),
              not message.unread or member.generation > message.read_through
            ), max(member.generation)}}
      )

    Map.new(Repo.all(query, prefix: @prefix))
  end

  defp normalize_batch(events, proof) do
    facts = Enum.map(events, &normalize(&1, proof))
    if Enum.any?(facts, &is_nil/1), do: {:error, :invalid_fact}, else: {:ok, facts}
  end

  defp normalize(
         %{
           recipient_id: recipient,
           scope: {scope, ref},
           occurred_at: %DateTime{} = time,
           actor_id: actor,
           source: source,
           proof: proof
         },
         proof
       )
       when recipient in 1..@max_id do
    with true <- scope?(scope, ref),
         true <-
           actor in 1..@max_id or
             (is_nil(actor) and match?({:request, _, _, _, :expired, :result}, source)),
         {type, id, group} <- identity(source, scope, recipient),
         reasons when is_list(reasons) <- reasons(source, type, id, group) do
      %{
        recipient_id: recipient,
        scope_type: Atom.to_string(scope),
        scope_ref: ref,
        occurrence_type: type,
        occurrence_ref: id,
        occurred_at: time,
        actor_id: actor,
        group: group,
        reasons: reasons,
        generations: generations(source, reasons)
      }
    else
      _ -> nil
    end
  end

  defp normalize(_, _), do: nil

  defp scope?(scope, 0) when scope in [:none, :shared], do: true
  defp scope?(scope, ref), do: scope in [:community, :binding] and ref in 1..@max_id

  defp identity({type, uuid, evidence}, :binding, _)
       when type in @article_occurrences and is_binary(uuid) and evidence == %{} do
    if byte_size(uuid) == 36 and Ecto.UUID.cast(uuid) == {:ok, uuid} do
      {to_string(type), uuid, nil}
    end
  end

  defp identity({:resource_change, ref, evidence}, :binding, _) when evidence == %{} do
    if solution_ref?(ref), do: {"resource_change", ref, nil}
  end

  defp identity({:publication, uuid}, :community, _) when is_binary(uuid) do
    if byte_size(uuid) == 36 and Ecto.UUID.cast(uuid) == {:ok, uuid} do
      {"publication", uuid, nil}
    end
  end

  defp identity({:request, type, id, revision, event, action}, scope, _)
       when type in @request_types and event in @request_events and action in @actions and
              revision in 1..@max_id and is_binary(id) do
    valid_scope =
      (type == :community_admin and scope == :community) or
        (type == :article_co_author and scope in [:binding, :shared])

    valid_action =
      (event == :created and action in [:invite, :apply]) or
        (event != :created and action == :result)

    if valid_scope and valid_action and byte_size(id) == 36 and Ecto.UUID.cast(id) == {:ok, id} do
      {"request", "#{type}:#{id}:#{revision}:#{event}", nil}
    end
  end

  defp identity({:comment, id, :comment, target, _}, scope, _)
       when scope in [:binding, :shared] and id in 1..@max_id and is_binary(target) and
              byte_size(target) == 36 do
    if Ecto.UUID.cast(target) == {:ok, target} do
      {"comment", to_string(id),
       %{group_type: "comment", target_type: "article", target_ref: target}}
    end
  end

  defp identity({:comment, id, :reply, target, _}, scope, _)
       when scope in [:binding, :shared] and id in 1..@max_id and target in 1..@max_id do
    {"comment", to_string(id),
     %{group_type: "reply", target_type: "comment", target_ref: to_string(target)}}
  end

  defp identity({:ticket, type, ref, sequence}, :binding, _)
       when type in [:published, :work_status_changed, :ticket_update] and is_binary(ref) and
              sequence in 1..@max_id do
    if byte_size(ref) == 36 and Ecto.UUID.cast(ref) == {:ok, ref} do
      {"ticket", "#{type}:#{ref}", nil}
    end
  end

  defp identity({:follow, id}, :none, recipient) when id in 1..@max_id do
    {"follow", Integer.to_string(id),
     %{group_type: "follow", target_type: "user", target_ref: to_string(recipient)}}
  end

  defp identity({type, instance, target, id}, scope, _)
       when type in @activity_types and type in [:upvote, :collect] and
              scope in [:shared, :binding] and
              target in [:article, :comment] and is_binary(instance) do
    with true <- byte_size(instance) <= 128,
         true <- Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_.\/:-]*\z/, instance),
         true <- String.downcase(instance) != "unknown",
         {:ok, ref} <- interaction_target(target, id) do
      {"interaction", instance,
       %{group_type: to_string(type), target_type: to_string(target), target_ref: ref}}
    else
      _ -> nil
    end
  end

  defp identity(_, _, _), do: nil

  defp interaction_target(:article, id) when is_binary(id) and byte_size(id) == 36 do
    if Ecto.UUID.cast(id) == {:ok, id}, do: {:ok, id}, else: {:error, :invalid_target}
  end

  defp interaction_target(:comment, id) when id in 1..@max_id, do: {:ok, to_string(id)}
  defp interaction_target(_, _), do: {:error, :invalid_target}

  defp generations({:comment, _, _, _, evidence}, reasons) do
    Map.new(reasons, fn {type, ref} = key ->
      reason = Map.fetch!(evidence, {String.to_existing_atom(type), ref})
      {key, if(reason.revoked, do: nil, else: elem(reason.inbox, 0))}
    end)
  end

  defp generations({:ticket, _, _, sequence}, reasons) do
    Map.new(reasons, &{&1, sequence})
  end

  defp generations(_, reasons), do: Map.new(reasons, &{&1, 1})

  defp reasons({type, _, %{}}, _, _, _) when type in @article_occurrences, do: []
  defp reasons({:resource_change, _, evidence}, _, _, _) when evidence == %{}, do: []
  defp reasons({:request, _, _, _, _, action}, _, id, _), do: [{"request", "#{id}:#{action}"}]

  defp reasons({:comment, _, _, _, evidence}, _, _, _) when evidence == %{}, do: []

  defp reasons({:comment, _, role, _, evidence}, _, _, _) when is_map(evidence) do
    history = %{
      shape: nil,
      withdrawn: false,
      display: nil,
      read: false,
      confirmed: MapSet.new(),
      pending: false,
      inbox_pending: false,
      email_pending: false,
      email: false,
      delta: %{mention: 0, notification: 0}
    }

    with true <- valid_evidence?(evidence),
         {:ok, %{display: {:group, :notification, ^role}, pending: false, confirmed: confirmed}} <-
           Attribution.decide(evidence, history, :visible, false),
         true <-
           Enum.all?(confirmed, fn {type, ref} ->
             type in [role, :subscription] and is_binary(ref) and byte_size(ref) <= 160 and
               Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_.\/:-]*\z/, ref) and
               String.downcase(ref) != "unknown"
           end) do
      revoked = for {key, reason} <- evidence, reason.revoked, do: key
      Enum.map(Enum.to_list(confirmed) ++ revoked, fn {type, ref} -> {to_string(type), ref} end)
    end
  end

  defp reasons({:comment, _, _, _, _}, _, _, _), do: nil
  defp reasons(_, type, id, group), do: [{if(group, do: group.group_type, else: type), id}]

  @doc "只从本人可见的请求行定位原请求。每次由当前请求权限查询返回详情，拒绝时不披露原始标识。"
  def request_detail(recipient, message_id, authorize) when is_function(authorize, 2) do
    query =
      from(m in "messages",
        join: n in "notice_facts",
        on: n.id == m.single_notice_id,
        join: r in "notice_reasons",
        on: r.notice_id == n.id and r.type == "request",
        where:
          m.recipient_id == ^recipient and m.id == ^message_id and m.visible and
            n.occurrence_type == "request" and is_nil(n.withdrawn_at) and is_nil(r.revoked_at),
        select: {n.occurrence_ref, r.instance_ref, n.scope_type, n.scope_ref}
      )

    with {identity, instance, scope_type, scope_ref} <- Repo.one(query, prefix: @prefix),
         [type, id, revision, event] <- String.split(identity, ":"),
         [^type, ^id, ^revision, ^event, action] <- String.split(instance, ":"),
         {revision, ""} <- Integer.parse(revision),
         {:ok, detail} <-
           authorize.(recipient, %{
             type: type,
             id: id,
             revision: revision,
             scope: {scope_type, scope_ref},
             event: event,
             action: action
           }) do
      {:ok, detail}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp persist(facts, operation) do
    recipients = facts |> Enum.map(& &1.recipient_id) |> Enum.uniq() |> Enum.sort()

    Repo.transact_result(fn ->
      locked =
        Repo.all(
          from(u in User,
            where: u.id in ^recipients,
            order_by: u.id,
            select: u.id,
            lock: "FOR NO KEY UPDATE"
          )
        )

      if locked == recipients do
        now = DateTime.utc_now()
        {:ok, operation.(facts, now)}
      else
        {:error, :missing_recipient}
      end
    end)
  end

  defp claim(fact, now, withdrawal) do
    attrs = Map.take(fact, [:occurred_at | @identity]) |> Map.put(:withdrawn_at, withdrawal)

    case Repo.insert_all("notice_facts", [timestamps(attrs, now)],
           prefix: @prefix,
           on_conflict: :nothing,
           returning: [:id]
         ) do
      {1, [%{id: id}]} ->
        {:new, id}

      {0, []} ->
        query =
          from(n in "notice_facts",
            where: ^Map.to_list(Map.take(fact, @identity)),
            select: %{id: n.id, withdrawn_at: n.withdrawn_at, occurred_at: n.occurred_at}
          )

        existing = Repo.one!(query, prefix: @prefix)
        verify_occurred_at(existing, fact)

        if is_nil(existing.withdrawn_at) do
          verify_occurrence(Map.fetch!(load_existing([fact]), key(fact)), fact)
        end

        {:existing, existing}
    end
  end

  defp create_batch_locked([], _now), do: []

  defp create_batch_locked(facts, now) do
    distinct =
      facts
      |> Enum.group_by(&key/1)
      |> Enum.map(fn {_, [first | _] = same} ->
        if Enum.any?(same, &(signature(&1) != signature(first))) do
          Repo.rollback(:identity_conflict)
        end

        Enum.each(same, &verify_occurred_at(first, &1))

        generations =
          Enum.reduce(same, %{}, fn fact, acc ->
            Map.merge(acc, fact.generations, fn
              _, nil, _ -> nil
              _, _, nil -> nil
              _, generation, generation -> generation
              _, _, _ -> Repo.rollback(:identity_conflict)
            end)
          end)

        %{first | reasons: Map.keys(generations), generations: generations}
      end)

    by_key = Map.new(distinct, &{key(&1), &1})
    distinct = facts |> Enum.uniq_by(&key/1) |> Enum.map(&Map.fetch!(by_key, key(&1)))

    ensure_interaction_actors(distinct)

    inputs =
      Enum.map(distinct, fn fact ->
        timestamps(Map.take(fact, [:occurred_at | @identity]), now)
      end)

    {_, inserted} =
      Repo.insert_all("notice_facts", inputs,
        prefix: @prefix,
        on_conflict: :nothing,
        returning: [:id | @identity]
      )

    new = Map.new(inserted, &{key(&1), &1.id})
    old = Enum.reject(distinct, &Map.has_key?(new, key(&1)))
    existing = load_existing(old)

    {results, _} =
      Enum.map_reduce(facts, MapSet.new(), fn fact, seen ->
        id = key(fact)

        cond do
          Map.has_key?(new, id) and not MapSet.member?(seen, id) ->
            {:created, MapSet.put(seen, id)}

          Map.has_key?(new, id) ->
            {:replayed, seen}

          true ->
            {replay_status(Map.fetch!(existing, id), fact), seen}
        end
      end)

    fresh = for fact <- distinct, id = new[key(fact)], do: Map.put(fact, :notice_id, id)

    additional =
      for fact <- old,
          [row | _] = rows <- [Map.fetch!(existing, key(fact))],
          is_nil(row.withdrawn_at),
          missing = fact.reasons -- Enum.map(rows, & &1.reason),
          missing != [] do
        Map.put(%{fact | reasons: missing}, :notice_id, row.notice_id)
      end

    revoke_existing_subscriptions(old, existing, now)
    write_reasons(fresh ++ additional, now)

    resumed =
      for fact <- additional,
          [%{member_id: nil} | _] <- [Map.fetch!(existing, key(fact))],
          do: fact

    write_fresh(fresh ++ resumed, now)
    results
  end

  defp ensure_interaction_actors(facts) do
    actors =
      for %{occurrence_type: "interaction", actor_id: id} <- facts, uniq: true, do: id

    if actors != [] do
      active =
        Repo.all(
          from(u in User,
            where: u.id in ^actors and is_nil(u.interaction_detached_at),
            order_by: u.id,
            select: u.id,
            lock: "FOR SHARE SKIP LOCKED"
          )
        )

      if active != Enum.sort(actors), do: Repo.rollback(:interaction_actor_unavailable)
    end
  end

  defp key(fact), do: Map.take(fact, @identity)

  defp signature(fact) do
    {fact.actor_id, fact.group,
     Enum.filter(fact.reasons, fn {type, _} = key ->
       type != "subscription" and not is_nil(fact.generations[key])
     end)}
  end

  defp load_existing([]), do: %{}

  defp load_existing(facts) do
    keys = Enum.map(facts, &key/1)

    types = %{
      recipient_id: :integer,
      scope_type: :string,
      scope_ref: :integer,
      occurrence_type: :string,
      occurrence_ref: :string
    }

    query =
      from(k in values(keys, types),
        join: n in "notice_facts",
        on:
          n.recipient_id == k.recipient_id and n.scope_type == k.scope_type and
            n.scope_ref == k.scope_ref and n.occurrence_type == k.occurrence_type and
            n.occurrence_ref == k.occurrence_ref,
        left_join: member in "message_members",
        as: :current,
        on: member.notice_id == n.id and member.active,
        left_join: message in "messages",
        on: message.id == member.message_id,
        left_lateral_join: prior in subquery(original_group(:current)),
        on: message.shape == "single",
        left_join: original in "messages",
        on: original.id == prior.message_id,
        left_join: reason in "notice_reasons",
        on: reason.notice_id == n.id,
        select:
          {map(n, ^@identity),
           %{
             notice_id: n.id,
             member_id: member.id,
             withdrawn_at: n.withdrawn_at,
             occurred_at: n.occurred_at,
             actor_id: member.actor_id,
             group_type: coalesce(message.group_type, original.group_type),
             target_ref: coalesce(message.target_ref, original.target_ref),
             target_type: coalesce(message.target_type, original.target_type),
             reason: {reason.type, reason.instance_ref},
             reason_id: reason.id,
             revoked_at: reason.revoked_at,
             inbox_generation: reason.inbox_generation
           }}
      )

    Repo.all(query, prefix: @prefix) |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  defp verify_occurred_at(row, %{occurrence_type: type} = fact)
       when type in ["follow", "publication", "edit", "tag", "comment", "interaction", "ticket"] do
    if DateTime.compare(row.occurred_at, fact.occurred_at) != :eq do
      Repo.rollback(:identity_conflict)
    end
  end

  defp verify_occurred_at(_, _), do: nil

  defp replay_status([%{withdrawn_at: time} = row | _], fact) when not is_nil(time) do
    verify_occurred_at(row, fact)
    :withdrawn
  end

  defp replay_status([%{member_id: nil} | _] = rows, %{occurrence_type: "comment"}) do
    if Enum.all?(rows, fn row ->
         elem(row.reason, 0) == "subscription" and not is_nil(row.revoked_at)
       end) do
      :created
    else
      Repo.rollback(:reconciliation_required)
    end
  end

  defp replay_status([row | _] = rows, fact) do
    verify_occurred_at(row, fact)
    actual = if row.group_type, do: Map.take(row, [:group_type, :target_type, :target_ref])

    if actual != fact.group or row.actor_id != fact.actor_id or
         (fact.occurrence_type == "ticket" and
            row.inbox_generation != Map.fetch!(fact.generations, row.reason)) or
         Enum.map(
           Enum.filter(
             rows,
             &(is_nil(&1.revoked_at) and elem(&1.reason, 0) not in ["subscription", "mention"])
           ),
           & &1.reason
         ) !=
           elem(signature(fact), 2) do
      Repo.rollback(:identity_conflict)
    end

    if Enum.any?(rows, &pending_revocation?(&1, fact)), do: :updated, else: :replayed
  end

  defp pending_revocation?(%{revoked_at: nil, reason: key} = row, fact) do
    case Map.fetch(fact.generations, key) do
      :error -> false
      {:ok, nil} when elem(key, 0) == "subscription" -> true
      {:ok, generation} when generation == row.inbox_generation -> false
      _ -> Repo.rollback(:identity_conflict)
    end
  end

  defp pending_revocation?(_, _), do: false

  defp revoke_existing_subscriptions(facts, existing, now) do
    removed =
      for fact <- facts,
          row <- Map.fetch!(existing, key(fact)),
          is_nil(row.withdrawn_at) and pending_revocation?(row, fact),
          do: {fact.recipient_id, row.reason_id}

    if removed != [] do
      ids = Enum.map(removed, &elem(&1, 1))
      recipients = removed |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> Enum.sort()
      Enum.each(recipients, &NotificationScan.invalidate(&1, now))

      Repo.update_all(
        from(r in "notice_reasons", where: r.id in ^ids and is_nil(r.revoked_at)),
        [set: [revoked_at: now, updated_at: now]],
        prefix: @prefix
      )
    end
  end

  defp verify_occurrence(
         [row | _],
         %{occurrence_type: type, scope_type: "binding"} = fact
       )
       when type in ["publication", "edit", "tag", "resource_change"] do
    verify_occurred_at(row, fact)
    if row.actor_id && row.actor_id != fact.actor_id, do: Repo.rollback(:identity_conflict)
  end

  defp verify_occurrence([row | _], %{occurrence_type: "comment"} = fact) do
    if row.actor_id && row.actor_id != fact.actor_id, do: Repo.rollback(:identity_conflict)

    if row.group_type && Map.take(row, [:group_type, :target_type, :target_ref]) != fact.group do
      Repo.rollback(:identity_conflict)
    end
  end

  defp verify_occurrence(rows, fact), do: replay_status(rows, fact)

  defp write_reasons([], _), do: nil

  defp write_reasons(facts, now) do
    reasons =
      for fact <- facts, {type, instance} = key <- fact.reasons do
        generation = Map.fetch!(fact.generations, key)

        timestamps(
          %{
            notice_id: fact.notice_id,
            type: type,
            instance_ref: instance,
            source_revision: 1,
            role_state: "proven",
            authorization_state: if(generation, do: "allowed", else: "denied"),
            inbox_generation: generation,
            confirmed_at: if(generation, do: now),
            revoked_at: if(is_nil(generation), do: now)
          },
          now
        )
      end

    Repo.insert_all("notice_reasons", reasons, prefix: @prefix)
  end

  defp write_fresh([], _), do: nil

  defp write_fresh(facts, now) do
    {singles, grouped} = Enum.split_with(facts, &is_nil(&1.group))
    {single_members, single_deltas} = singles(singles, now)
    {group_members, group_deltas} = groups(grouped, now)
    Repo.insert_all("message_members", single_members ++ group_members, prefix: @prefix)
    summaries(single_deltas ++ group_deltas, now)
  end

  defp singles([], _), do: {[], []}

  defp singles(facts, now) do
    rows =
      Enum.map(facts, fn fact ->
        Map.merge(Map.take(fact, @scope), %{
          single_notice_id: fact.notice_id,
          shape: "single",
          stream: "notification",
          activity_at: fact.occurred_at,
          visible: true,
          unread: true
        })
        |> timestamps(now)
      end)

    {_, inserted} =
      Repo.insert_all("messages", rows, prefix: @prefix, returning: [:id, :single_notice_id])

    ids = Map.new(inserted, &{&1.single_notice_id, &1.id})
    members = Enum.map(facts, fn fact -> member(fact, ids[fact.notice_id], nil, now) end)
    {members, Enum.map(facts, & &1.recipient_id)}
  end

  @group_fields @scope ++ [:group_type, :target_type, :target_ref]
  defp groups([], _), do: {[], []}

  defp groups(facts, now) do
    grouped = Enum.group_by(facts, &Map.merge(Map.take(&1, @scope), &1.group))
    keys = Map.keys(grouped)

    types = %{
      recipient_id: :integer,
      scope_type: :string,
      scope_ref: :integer,
      group_type: :string,
      target_type: :string,
      target_ref: :string
    }

    query =
      from(k in values(keys, types),
        join: m in "messages",
        on:
          m.recipient_id == k.recipient_id and m.scope_type == k.scope_type and
            m.scope_ref == k.scope_ref and m.group_type == k.group_type and
            m.target_type == k.target_type and
            m.target_ref == k.target_ref and is_nil(m.closed_at),
        select:
          {map(m, ^@group_fields),
           %{id: m.id, generation: m.latest_generation, activity: m.activity_at, unread: m.unread}}
      )

    old = Map.new(Repo.all(query, prefix: @prefix))

    rows =
      Enum.map(grouped, fn {key, entries} ->
        row = old[key] || %{generation: 0, activity: nil}
        times = Enum.map(entries, & &1.occurred_at)
        latest = Enum.max(Enum.reject([row.activity | times], &is_nil/1), DateTime)

        Map.merge(key, %{
          shape: "group",
          stream: "notification",
          visible: true,
          unread: true,
          activity_at: latest,
          latest_generation: row.generation + length(entries),
          read_through: 0
        })
        |> timestamps(now)
      end)

    {updates, inserts} = Enum.split_with(rows, &Map.has_key?(old, Map.take(&1, @group_fields)))
    update_groups(updates, old, now)

    {_, inserted} =
      Repo.insert_all("messages", inserts, prefix: @prefix, returning: [:id | @group_fields])

    ids = Map.new(inserted, &{Map.take(&1, @group_fields), &1.id})

    members =
      for {key, entries} <- grouped, {fact, offset} <- Enum.with_index(entries, 1) do
        row = old[key] || %{generation: 0, id: ids[key]}
        member(fact, row.id, row.generation + offset, now)
      end

    deltas = for key <- keys, !old[key] or not old[key].unread, do: key.recipient_id
    {members, deltas}
  end

  defp update_groups([], _, _), do: nil

  defp update_groups(rows, old, now) do
    values =
      Enum.map(rows, fn row ->
        %{
          id: old[Map.take(row, @group_fields)].id,
          generation: row.latest_generation,
          activity: row.activity_at
        }
      end)

    query =
      from(m in "messages",
        join:
          v in values(values, %{id: :integer, generation: :integer, activity: :utc_datetime_usec}),
        on: m.id == v.id,
        update: [
          set: [
            latest_generation: v.generation,
            activity_at: v.activity,
            unread: true,
            visible: true,
            updated_at: ^now
          ],
          inc: [revision: 1]
        ]
      )

    Repo.update_all(query, [], prefix: @prefix)
  end

  defp member(fact, message_id, generation, now) do
    Map.merge(Map.take(fact, @scope), %{
      notice_id: fact.notice_id,
      message_id: message_id,
      shape: if(generation, do: "group", else: "single"),
      generation: generation,
      single_notice_id: if(is_nil(generation), do: fact.notice_id),
      actor_id: fact.actor_id,
      occurred_at: fact.occurred_at
    })
    |> timestamps(now)
  end

  defp summaries([], _), do: nil

  defp summaries(recipients, now) do
    rows =
      for {recipient, count} <- Enum.frequencies(recipients) do
        timestamps(
          %{recipient_id: recipient, stream: "notification", visible_unread_count: count},
          now
        )
      end

    conflict =
      from(s in "unread_summaries",
        update: [
          set: [
            visible_unread_count:
              s.visible_unread_count + fragment("EXCLUDED.visible_unread_count"),
            updated_at: ^now
          ],
          inc: [revision: 1]
        ]
      )

    Repo.insert_all("unread_summaries", rows,
      prefix: @prefix,
      conflict_target: [:recipient_id, :stream],
      on_conflict: conflict
    )
  end

  @doc "仅在原身份退出事务中终止互动事实，保留原发生及阅读凭据。"
  def detach_actor_in_transaction(%User{id: actor, interaction_detached_at: time})
      when not is_nil(time) do
    if Repo.in_transaction?() do
      rows =
        Repo.all(
          from(m in "message_members",
            join: n in "notice_facts",
            on: n.id == m.notice_id,
            where:
              (m.actor_id == ^actor or m.recipient_id == ^actor) and
                n.occurrence_type == "interaction",
            select: {m.recipient_id, m.notice_id},
            order_by: [m.recipient_id, m.notice_id]
          ),
          prefix: @prefix
        )

      recipients = Enum.uniq(Enum.map(rows, &elem(&1, 0)))

      locked =
        Repo.all(
          from(u in User,
            where: u.id in ^recipients,
            select: u.id,
            order_by: u.id,
            lock: "FOR NO KEY UPDATE SKIP LOCKED"
          )
        )

      if locked == recipients do
        with {:ok, :retired} <- retire_and_redact(rows, actor, DateTime.utc_now()) do
          {:ok, recipients}
        end
      else
        {:error, :interaction_identity_cleanup_busy}
      end
    else
      {:error, :transaction_required}
    end
  end

  def detach_actor_in_transaction(_), do: {:error, :interaction_identity_active}

  @doc "调用方已持有原收件人锁。按已核实的原事实撤回并清理参与者投影。"
  def retire_and_redact([], _, _), do: {:ok, :retired}

  def retire_and_redact(rows, actor, now) do
    recipients = Enum.uniq(Enum.map(rows, &elem(&1, 0)))
    ids = Enum.map(rows, &elem(&1, 1))

    with {:ok, :invalidated} <-
           NotificationScan.invalidate_access_in_transaction(recipients, now) do
      retire_notices(ids, now)

      {_, messages} =
        Repo.update_all(
          from(m in "message_members",
            where: m.notice_id in ^ids and (m.actor_id == ^actor or m.recipient_id == ^actor),
            select: m.message_id
          ),
          [set: [actor_id: nil, updated_at: now]],
          prefix: @prefix
        )

      Repo.delete_all(
        from(a in "inbox_scan_actors",
          join: m in "messages",
          on: m.id == a.message_id,
          where: a.message_id in ^messages and (a.actor_id == ^actor or m.recipient_id == ^actor)
        ),
        prefix: @prefix
      )

      {:ok, :retired}
    end
  end

  defp retire(fact, now) do
    case claim(fact, now, now) do
      {:new, _} ->
        :withdrawn

      {:existing, %{withdrawn_at: nil, id: id}} ->
        NotificationScan.invalidate(fact.recipient_id, now)
        retire_notices([id], now)
        :withdrawn

      {:existing, _} ->
        :replayed
    end
  end

  defp retire_notices(ids, now) do
    Repo.update_all(
      from(n in "notice_facts", where: n.id in ^ids and is_nil(n.withdrawn_at)),
      [set: [withdrawn_at: now, updated_at: now]],
      prefix: @prefix
    )

    Repo.delete_all(from(w in "notice_waits", where: w.notice_id in ^ids), prefix: @prefix)

    Repo.update_all(
      from(r in "notice_reasons", where: r.notice_id in ^ids and is_nil(r.revoked_at)),
      [set: [revoked_at: now, updated_at: now]],
      prefix: @prefix
    )

    {_, affected} =
      Repo.update_all(
        from(m in "message_members",
          where: m.notice_id in ^ids and m.active,
          select: {m.recipient_id, m.message_id}
        ),
        [set: [active: false, visible: false, withdrawn_at: now, updated_at: now]],
        prefix: @prefix
      )

    for {recipient, message} <- Enum.uniq(affected) do
      refresh(recipient, message, now)
    end
  end

  defp refresh(recipient, id, now) do
    row =
      Repo.one!(
        from(m in "messages",
          where: m.id == ^id,
          select: %{
            unread: m.unread,
            shape: m.shape,
            read_at: m.read_at,
            stream: m.stream,
            through: m.read_through,
            closed_at: m.closed_at
          }
        ),
        prefix: @prefix
      )

    remaining = from(m in "message_members", where: m.message_id == ^id and m.active)

    latest =
      Repo.one!(from(m in remaining, where: m.visible, select: max(m.occurred_at)),
        prefix: @prefix
      )

    open =
      row.shape == "group" and
        Repo.exists?(from(m in remaining, where: m.generation > ^row.through), prefix: @prefix)

    unread =
      case row.shape do
        "single" ->
          is_nil(row.read_at) and not is_nil(latest)

        "group" ->
          open and
            Repo.exists?(from(m in remaining, where: m.generation > ^row.through and m.visible),
              prefix: @prefix
            )
      end

    closed = if row.shape == "group" and not open, do: row.closed_at || now, else: row.closed_at

    update_row("messages", id,
      visible: not is_nil(latest),
      unread: unread,
      activity_at: latest,
      closed_at: closed,
      updated_at: now
    )

    if row.unread and not unread, do: adjust_summary(recipient, -1, now, row.stream)
    if not row.unread and unread, do: adjust_summary(recipient, 1, now, row.stream)
  end

  defp adjust_summary(recipient, delta, now, stream) do
    key = %{recipient_id: recipient, stream: stream}

    Repo.insert_all("unread_summaries", [timestamps(key, now)],
      prefix: @prefix,
      on_conflict: :nothing
    )

    {1, _} =
      Repo.update_all(
        from(s in "unread_summaries", where: ^Map.to_list(key)),
        [inc: [visible_unread_count: delta, revision: 1], set: [updated_at: now]],
        prefix: @prefix
      )
  end

  defp update_row(table, id, fields) do
    {1, _} =
      Repo.update_all(
        from(row in table, where: row.id == ^id),
        [set: fields, inc: [revision: 1]],
        prefix: @prefix
      )
  end

  defp timestamps(attrs, now), do: Map.merge(attrs, %{inserted_at: now, updated_at: now})
end
