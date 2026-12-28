defmodule GroupherServer.Messaging.DeliveryStore do
  @moduledoc """
  MSG5.a 隔离写入。原 Notice 分配投递身份，排期及冻结服从同一行锁。
  仅允许同步内存替身。调用前重新读取夹具证据，禁止在事务中执行网络请求。

      Notice -> Delivery -> frozen Attempt -> isolated provider -> reconciliation
  """

  import Ecto.Query

  alias GroupherServer.{Messaging, Repo}
  alias Messaging.{DeliveryAttempt, DeliveryRoute, DeliverySchedule, DeliveryWindow}

  @lease_seconds 30
  @attempt_states %{"unknown" => :unknown, "confirmed" => :confirmed, "released" => :released}
  @outcomes %{
    nil => nil,
    "accepted" => :accepted,
    "key_permanently_closed" => :key_permanently_closed,
    "permanent_rejection" => :permanent_rejection,
    "credentials_expired" => :credentials_expired,
    "response_lost" => :response_lost,
    "unclassified" => :unclassified
  }
  @isolated Mix.env() == :test
  @disclosures %{"private" => :private, "public" => :public}
  @eligibilities %{"planned" => :planned, "invalid" => :invalid, "deferred" => :deferred}
  @frequencies %{"immediate" => :immediate, "daily" => :daily, "weekly" => :weekly}

  @doc "以原 Notice 和范围分配或重排。重复修订拒绝，不能覆盖冻结归属。"
  def plan(notice_id, scope, revision, route, due) do
    transaction(fn -> plan_locked(notice_id, scope, revision, route, due) end)
  end

  @doc "在原通知事务中排期，沿用唯一身份和冻结保护。"
  def plan_in_transaction(notice_id, revision, route, due) do
    if Repo.in_transaction?() do
      {:ok, plan_locked(notice_id, "notice", revision, route, due)}
    else
      {:error, :transaction_required}
    end
  end

  defp plan_locked(notice_id, scope, revision, route, due) do
    recipient =
      Repo.one!(
        from(n in "notice_facts",
          prefix: "messaging",
          where: n.id == ^notice_id,
          select: n.recipient_id,
          lock: "FOR NO KEY UPDATE"
        )
      )

    row =
      timestamps(%{
        notice_id: notice_id,
        channel: "email",
        delivery_scope: scope,
        state: "pending"
      })

    case Repo.insert_all("notice_deliveries", [row],
           prefix: "messaging",
           returning: [:id],
           on_conflict: :nothing,
           conflict_target: [:notice_id, :channel, :delivery_scope]
         ) do
      {1, [%{id: id}]} ->
        save_plan(%DeliverySchedule{}, id, recipient, revision, route, due)

      {0, []} ->
        id =
          Repo.one!(
            from(d in "notice_deliveries",
              prefix: "messaging",
              where:
                d.notice_id == ^notice_id and d.channel == "email" and
                  d.delivery_scope == ^scope,
              select: d.id
            )
          )

        schedule = lock_items([id], [notice_id])
        item = Map.get(schedule.items, id) || Repo.rollback(:missing_schedule)

        schedule =
          if item.attempt && released?(id),
            do: put_in(schedule.items[id].attempt, nil),
            else: schedule

        save_plan(schedule, id, elem(item.route, 0), revision, route, due)
    end
  end

  defp released?(id) do
    Repo.exists?(
      from(d in "notice_deliveries",
        prefix: "messaging",
        where: d.id == ^id and d.state == "cancelled"
      )
    )
  end

  defp save_plan(schedule, id, recipient, revision, {recipient, address, disclosure} = route, due) do
    planned = result(DeliverySchedule.plan(schedule, id, revision, route, due))
    slot = planned.items[id].slot
    {encoded, due_at} = encode_slot(slot)

    row =
      timestamps(%{
        delivery_id: id,
        address_revision: address,
        disclosure: to_string(disclosure),
        slot: encoded,
        due_at: due_at,
        eligibility: "planned",
        owner: nil,
        attempt_id: nil
      })

    fields = [
      :address_revision,
      :disclosure,
      :slot,
      :due_at,
      :eligibility,
      :owner,
      :attempt_id,
      :updated_at
    ]

    Repo.insert_all("email_deliveries", [row],
      prefix: "messaging",
      conflict_target: [:delivery_id],
      on_conflict: {:replace, fields}
    )
    |> ensure_written(1)

    state = if slot, do: "pending", else: "cancelled"

    Repo.update_all(from(d in "notice_deliveries", prefix: "messaging", where: d.id == ^id),
      set: [generation: revision, state: state, updated_at: now()]
    )
    |> ensure_written(1)

    id
  end

  defp save_plan(_, _, _, _, _, _), do: Repo.rollback(:invalid_route)

  @doc "同一收件人的到期候选。候选不授予领取权限，调用方须按目标和窗口重新组包。"
  def scan_due(recipient, now, limit)
      when is_integer(recipient) and recipient > 0 and is_integer(now) and limit in 1..100 do
    ids =
      Repo.all(
        from([d, n, e] in due_query(now, limit),
          where: n.recipient_id == ^recipient,
          order_by: [e.due_at, d.id],
          select: d.id
        )
      )

    {:ok, ids}
  end

  def scan_due(_, _, _), do: {:error, :invalid_scan}

  @doc "按稳定投递游标恢复到期项目，返回收件人和原投递 ID。"
  def scan_notice_page(after_id, now, limit)
      when is_integer(after_id) and after_id >= 0 and is_integer(now) and limit in 1..100 do
    rows =
      Repo.all(
        from([d, n, _] in due_query(now, limit),
          where: d.delivery_scope == "notice" and d.id > ^after_id,
          order_by: d.id,
          select: {d.id, n.recipient_id}
        )
      )

    {:ok, rows}
  end

  def scan_notice_page(_, _, _), do: {:error, :invalid_scan}

  defp due_query(now, limit) do
    due_at = DateTime.from_unix!(now)
    cutoff = DateTime.from_unix!(now - @lease_seconds)

    from(d in "notice_deliveries",
      prefix: "messaging",
      join: n in "notice_facts",
      prefix: "messaging",
      on: n.id == d.notice_id,
      join: e in "email_deliveries",
      prefix: "messaging",
      on: e.delivery_id == d.id,
      where:
        is_nil(n.withdrawn_at) and d.state == "pending" and
          e.eligibility == "planned",
      where: is_nil(e.attempt_id) and e.due_at <= ^due_at,
      where: is_nil(e.owner) or e.updated_at <= ^cutoff,
      limit: ^limit
    )
  end

  @doc "按投递 ID 分页找待复核项目，重排须提供新修订及当前依据。"
  def scan_deferred(recipient, after_id, limit)
      when is_integer(recipient) and recipient > 0 and is_integer(after_id) and after_id >= 0 and
             limit in 1..100 do
    rows =
      Repo.all(
        from([_, n, _] in deferred_query(after_id, limit), where: n.recipient_id == ^recipient)
      )

    {:ok, rows}
  end

  def scan_deferred(_, _, _), do: {:error, :invalid_scan}

  @doc "仅补扫无冻结尝试的原通知，不将未知包重新入队。"
  def scan_deferred_page(after_id, limit)
      when is_integer(after_id) and after_id >= 0 and limit in 1..100 do
    rows =
      Repo.all(
        from([d, n, _] in deferred_query(after_id, limit),
          where: d.delivery_scope == "notice",
          select_merge: %{recipient: n.recipient_id}
        )
      )

    {:ok, rows}
  end

  def scan_deferred_page(_, _), do: {:error, :invalid_scan}

  defp deferred_query(after_id, limit) do
    from(d in "notice_deliveries",
      prefix: "messaging",
      join: n in "notice_facts",
      prefix: "messaging",
      on: n.id == d.notice_id,
      join: e in "email_deliveries",
      prefix: "messaging",
      on: e.delivery_id == d.id,
      where: is_nil(n.withdrawn_at) and d.id > ^after_id and d.state == "cancelled",
      where: e.eligibility == "deferred" and is_nil(e.attempt_id),
      order_by: d.id,
      limit: ^limit,
      select: %{id: d.id, notice_id: d.notice_id, scope: d.delivery_scope, revision: d.generation}
    )
  end

  @doc "同一批按投递 ID 顺序加锁。未冻结领取在 30 秒后过期，重排立即作废旧领取。"
  def claim(ids, owner, now, enabled)
      when length(ids) in 1..100 and is_binary(owner) and is_integer(now) do
    if Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_-]{0,127}\z/, owner) do
      claim_due(ids, owner, now, enabled)
    else
      {:error, :not_claimable}
    end
  end

  def claim(_, _, _, _), do: {:error, :not_claimable}

  @doc "领取前复核当前地址，旧排期作废且不占用后续扫描。"
  def claim_notice(recipient, id, owner, now) do
    transaction(fn ->
      route = DeliveryRoute.current_in_transaction(recipient)
      schedule = lock_items([id])
      item = schedule.items[id]

      unless item && is_nil(item.attempt) && item.eligibility == :planned &&
               match?({^recipient, _, _, _, _, :email, "notice"}, item.business_key) do
        Repo.rollback(:not_claimable)
      end

      case route do
        {:ok, %{address_revision: revision}} when item.route == {recipient, revision, :private} ->
          claim_locked(schedule, [id], owner, now, true)

        _ ->
          update_items([id], owner: nil, slot: nil, due_at: nil, eligibility: "invalid")
          update_state([id], "cancelled")
          :skipped
      end
    end)
  end

  defp claim_due(ids, owner, now, enabled) do
    transaction(fn ->
      claim_locked(lock_items(ids), ids, owner, now, enabled)
    end)
  end

  defp claim_locked(schedule, ids, owner, now, enabled) do
    items =
      Map.new(schedule.items, fn {id, item} ->
        if is_nil(item.attempt) and item.claimed_at + @lease_seconds <= now do
          {id, %{item | owner: nil}}
        else
          {id, item}
        end
      end)

    {_, claim} =
      result(DeliverySchedule.claim(%{schedule | items: items}, ids, owner, now, enabled))

    update_items(ids, owner: owner, updated_at: DateTime.from_unix!(now))
    Map.put(claim, :claimed_at, now)
  end

  @doc "从锁内读取当前证据，原子提交逐项分流、请求及归属。"
  def freeze(claim, identity, request_ref, current) do
    freeze_isolated(claim, identity, request_ref, current, nil)
  end

  @doc "隔离授权路径先锁本人账户和地址，再核对每项原始邮件资格。"
  def freeze_verified(recipient, claim, identity, request_ref, current)
      when is_integer(recipient) do
    freeze_isolated(claim, identity, request_ref, current, recipient)
  end

  defp freeze_isolated(claim, identity, request_ref, current, recipient) do
    if @isolated do
      freeze_with_route(claim, identity, request_ref, current, recipient)
    else
      {:error, :route_denied}
    end
  end

  defp freeze_with_route(claim, identity, request_ref, current, recipient) do
    transaction(fn ->
      route = lock_route(recipient)
      if map_size(claim.revisions) not in 1..100, do: Repo.rollback(:stale_claim)
      schedule = lock_items(Map.keys(claim.revisions))

      evidence = current.()
      validate_lease(schedule, claim, evidence)
      unless current_routes?(schedule, evidence[:routes]), do: Repo.rollback(:stale_claim)

      {_, frozen} =
        result(DeliverySchedule.freeze_checked(schedule, claim, identity, request_ref, evidence))

      for status <- [:invalid, :deferred] do
        ids = for {id, {:error, ^status}} <- frozen.outcomes, do: id

        if ids != [] do
          update_items(ids, owner: nil, slot: nil, due_at: nil, eligibility: to_string(status))
          update_state(ids, "cancelled")
        end
      end

      if frozen.attempt do
        attempt_id = persist_attempt(frozen, claim.revisions)

        if route do
          result(
            DeliveryRoute.freeze_authority(attempt_id, recipient, route, schedule, frozen.attempt)
          )
        end
      end

      frozen
    end)
  end

  @doc "首次调用沿用原领取窗口，过期后只可对账。"
  def lease_valid?(start, now) do
    is_integer(start) and is_integer(now) and now >= start and now < start + @lease_seconds
  end

  defp validate_lease(schedule, %{claimed_at: start}, %{now: now}) do
    unless lease_valid?(start, now) and
             Enum.all?(schedule.items, fn {_id, item} -> item.claimed_at == start end) do
      Repo.rollback(:stale_claim)
    end
  end

  defp validate_lease(_, _, _), do: Repo.rollback(:stale_claim)

  defp persist_attempt(%{attempt: attempt, outcomes: outcomes}, revisions) do
    {:email, account, key, generation} = attempt.identity

    row =
      timestamps(%{
        account: account,
        request_key: key,
        generation: generation,
        owner: attempt.owner,
        request_ref: attempt.request_ref,
        message: attempt.message,
        item_count: length(attempt.items)
      })

    id =
      case Repo.insert_all("email_attempts", [row],
             prefix: "messaging",
             returning: [:id],
             on_conflict: :nothing,
             conflict_target: [:account, :request_key]
           ) do
        {0, []} -> Repo.rollback(:stale_claim)
        {1, [%{id: id}]} -> id
      end

    rows =
      for delivery <- attempt.items do
        {:ok, reason} = outcomes[delivery]

        %{
          attempt_id: id,
          delivery_id: delivery,
          revision: revisions[delivery],
          continuity: attempt.continuity[delivery],
          reason: to_string(reason)
        }
      end

    Repo.insert_all("email_attempt_items", rows, prefix: "messaging")
    |> ensure_written(length(attempt.items))

    update_items(attempt.items, attempt_id: id)
    update_state(attempt.items, "unknown")
    id
  end

  defp update_items(ids, changes) do
    Repo.update_all(
      from(e in "email_deliveries", prefix: "messaging", where: e.delivery_id in ^ids),
      set: Keyword.put_new(changes, :updated_at, now())
    )
    |> ensure_written(length(ids))
  end

  defp update_state(ids, state) do
    accepted_at = if state == "accepted", do: DateTime.utc_now(:second)

    Repo.update_all(from(d in "notice_deliveries", prefix: "messaging", where: d.id in ^ids),
      set: [state: state, accepted_at: accepted_at, updated_at: now()]
    )
    |> ensure_written(length(ids))
  end

  @doc "隔离对账读取稳定业务身份，按原尝试和整包锁序校验归属。"
  def proof(identity) do
    transaction(fn ->
      {_, schedule, attempt} = lock_attempt(identity)
      keys = Enum.map(attempt.items, &schedule.items[&1].business_key) |> Enum.sort()
      %{identity: identity, keys: keys, state: attempt.state, started: attempt.started}
    end)
  end

  @doc "首次领取独立提交。第二次复核后只调用同步内存替身，失联只允许原键对账。"
  def invoke(identity, current, provider) do
    invoke_isolated(identity, current, provider, nil)
  end

  @doc "仅限同步内存替身。两次复核都须匹配冻结时的账户、地址及原始资格。"
  def invoke_verified(recipient, identity, current, provider) when is_integer(recipient) do
    invoke_isolated(identity, current, provider, recipient)
  end

  @doc "只读复核冻结记录和原始资格，不领取、不调用供应商。"
  def check_verified(recipient, identity, evidence) when is_integer(recipient) do
    transaction(fn ->
      {_, schedule, attempt} = lock_attempt(identity, {:invoke, recipient})
      verify_request(schedule, attempt, evidence)
      :verified
    end)
  end

  defp invoke_isolated(identity, current, provider, recipient) do
    if @isolated do
      invoke_with_route(identity, current, provider, recipient)
    else
      {:error, :route_denied}
    end
  end

  defp invoke_with_route(identity, current, provider, recipient) do
    with {:ok, :claimed} <-
           transaction(fn ->
             {id, schedule, attempt} = lock_attempt(identity, {:invoke, recipient})
             verify_request(schedule, attempt, current.())

             update_attempt(id, started: true)
             :claimed
           end) do
      transaction(fn ->
        {_, schedule, attempt} = lock_attempt(identity, {:invoke, recipient})
        if not attempt.started, do: Repo.rollback(:reconcile_only)
        # 仅复核刚提交的领取，不持久化第二次许可。
        {_, account, key, _} = identity
        checking = put_in(schedule.attempts[{account, key}], %{attempt | started: false})
        verify_request(checking, attempt, current.())
        provider.(attempt.message)
      end)
    end
  end

  defp current_routes?(schedule, routes) when is_map(routes) do
    Enum.all?(schedule.items, fn {id, item} ->
      is_nil(item.withdrawn_at) and item.route == routes[id]
    end)
  end

  defp current_routes?(_, _), do: false

  defp verify_request(schedule, attempt, evidence) do
    if evidence[:message] != attempt.message or not current_routes?(schedule, evidence[:routes]) do
      Repo.rollback(:reconcile_only)
    end

    result(DeliverySchedule.start(schedule, attempt.identity, evidence))
  end

  @doc "原身份对账。终局重放不写；封键后仍需更高修订才能重新排期。"
  def observe({identity, _} = event) do
    transaction(fn ->
      {id, _, attempt} = lock_attempt(identity)
      updated = result(DeliveryAttempt.observe(attempt, event))

      if updated != attempt do
        if updated.state == :confirmed, do: store_receipt(id, event)

        {outcome, delay} =
          case updated.outcome do
            {:rate_limited, seconds} -> {"rate_limited", seconds}
            other -> {to_string(other), nil}
          end

        update_attempt(id,
          state: to_string(updated.state),
          outcome: outcome,
          retry_after_seconds: delay
        )

        case updated.state do
          :confirmed -> update_state(updated.items, "accepted")
          :released -> update_state(updated.items, "cancelled")
          :unknown -> {:ok, :unchanged}
        end
      end

      updated
    end)
  end

  defp store_receipt(id, {{:email, account, _, _}, {:accepted, reference}}) do
    digest = :crypto.hash(:sha256, :erlang.term_to_binary({account, reference}, [:deterministic]))
    row = %{attempt_id: id, receipt_digest: digest, inserted_at: now()}

    case Repo.insert_all("email_receipts", [row], prefix: "messaging", on_conflict: :nothing) do
      {1, nil} -> {:ok, :recorded}
      _ -> Repo.rollback(:receipt_conflict)
    end
  end

  defp update_attempt(id, changes) do
    Repo.update_all(from(a in "email_attempts", prefix: "messaging", where: a.id == ^id),
      set: [updated_at: now()] ++ changes
    )
    |> ensure_written(1)
  end

  defp lock_route(nil), do: nil
  defp lock_route(recipient), do: result(DeliveryRoute.current_in_transaction(recipient))

  defp lock_attempt(identity, mode \\ :observe)

  defp lock_attempt({:email, account, key, generation} = identity, mode) do
    query =
      from(a in "email_attempts",
        prefix: "messaging",
        where: a.account == ^account and a.request_key == ^key and a.generation == ^generation,
        lock: "FOR UPDATE",
        select:
          {a.id, a.owner, a.request_ref, a.message, a.item_count, a.state, a.started, a.outcome,
           a.retry_after_seconds}
      )

    case Repo.one(query) do
      nil ->
        Repo.rollback(:attempt_mismatch)

      {id, owner, ref, message, count, state, started, outcome, delay} ->
        rows =
          Repo.all(
            from(i in "email_attempt_items",
              prefix: "messaging",
              where: i.attempt_id == ^id,
              order_by: i.delivery_id,
              select: {i.delivery_id, i.revision, i.continuity}
            )
          )

        ids = Enum.map(rows, &elem(&1, 0))

        route = lock_attempt_route(mode)

        schedule = lock_items(ids)

        if length(rows) != count or
             (state != "released" and not owned?(schedule, rows, identity, owner)) do
          Repo.rollback(:ownership_lost)
        end

        continuity = Map.new(rows, fn {delivery, _, epoch} -> {delivery, epoch} end)

        attempt = %DeliveryAttempt{
          identity: identity,
          items: ids,
          owner: owner,
          request_ref: ref,
          message: decode_message(message, key),
          continuity: continuity,
          state: decode(@attempt_states, state),
          started: started,
          outcome: decode_outcome(outcome, delay)
        }

        verify_attempt_route(mode, id, route, schedule, attempt)

        {id, %{schedule | attempts: %{{account, key} => attempt}}, attempt}
    end
  end

  defp lock_attempt(_identity, _mode), do: Repo.rollback(:attempt_mismatch)

  defp lock_attempt_route({:invoke, recipient}), do: lock_route(recipient)
  defp lock_attempt_route(:observe), do: nil

  defp verify_attempt_route({:invoke, recipient}, id, route, schedule, attempt) do
    DeliveryRoute.verify_authority(id, recipient, route, schedule, attempt)
  end

  defp verify_attempt_route(:observe, _, _, _, _), do: {:ok, :observe}

  defp owned?(schedule, rows, identity, owner) do
    Enum.all?(rows, fn {delivery, revision, _} ->
      match?(%{attempt: ^identity, revision: ^revision, owner: ^owner}, schedule.items[delivery])
    end)
  end

  # 尝试（如有）先锁，事实按自身 ID 去重排序，最后才是投递与排期。
  # 同一事实可以跨多个投递范围，不能依赖 Delivery ID 的次序锁事实。
  defp lock_items(ids) do
    notices =
      from(d in "notice_deliveries",
        prefix: "messaging",
        where: d.id in ^ids,
        select: d.notice_id
      )

    locked =
      Repo.all(
        from(n in "notice_facts",
          prefix: "messaging",
          where: n.id in subquery(notices),
          order_by: n.id,
          select: n.id,
          lock: "FOR NO KEY UPDATE"
        )
      )

    lock_items(ids, locked)
  end

  defp lock_items(ids, locked) do
    query =
      from(d in "notice_deliveries",
        prefix: "messaging",
        join: n in "notice_facts",
        on: n.id == d.notice_id,
        join: e in "email_deliveries",
        on: e.delivery_id == d.id,
        left_join: a in "email_attempts",
        on: a.id == e.attempt_id,
        where: d.id in ^ids and d.notice_id in ^locked,
        order_by: d.id,
        lock: fragment("FOR UPDATE OF ?, ?", d, e),
        select:
          {d.id, d.generation, n.recipient_id, e.address_revision, e.disclosure, e.slot, e.owner,
           e.eligibility, a.account, a.request_key, a.generation, d.state, e.updated_at,
           n.withdrawn_at, n.scope_type, n.scope_ref, n.occurrence_type, n.occurrence_ref,
           d.delivery_scope}
      )

    items =
      Map.new(Repo.all(query, prefix: "messaging"), fn {id, revision, recipient, address,
                                                        disclosure, slot, owner, status, account,
                                                        key, generation, state, updated_at,
                                                        withdrawn_at, scope_type, scope_ref,
                                                        occurrence_type, occurrence_ref,
                                                        delivery_scope} ->
        identity =
          case state do
            "pending" when is_nil(key) ->
              nil

            "cancelled" when is_nil(key) ->
              nil

            state when state in ["unknown", "accepted", "cancelled"] and not is_nil(key) ->
              {:email, account, key, generation}

            _ ->
              Repo.rollback(:invalid_persisted_delivery)
          end

        {id,
         %{
           revision: revision,
           business_key:
             {recipient, scope_type, scope_ref, occurrence_type, occurrence_ref, :email,
              delivery_scope},
           route: {recipient, address, decode(@disclosures, disclosure)},
           slot: decode_slot(slot),
           owner: owner,
           claimed_at: DateTime.to_unix(updated_at),
           withdrawn_at: withdrawn_at,
           eligibility: decode(@eligibilities, status),
           attempt: identity
         }}
      end)

    %DeliverySchedule{items: items}
  end

  defp encode_slot(nil), do: {nil, nil}

  defp encode_slot({frequency, %DeliveryWindow{} = window}) do
    {Map.put(Map.from_struct(window), :frequency, frequency), DateTime.from_unix!(window.due_at)}
  end

  defp encode_slot({frequency, second}) do
    {%{frequency: frequency, due_at: second}, DateTime.from_unix!(second)}
  end

  defp decode_message(
         %{
           "request_key" => key,
           "subject" => subject,
           "body" => body,
           "reauthorize_path" => path
         } = message,
         key
       )
       when map_size(message) == 4 and is_binary(subject) and is_binary(body) and is_binary(path) do
    %{request_key: key, subject: subject, body: body, reauthorize_path: path}
  end

  defp decode_message(_, _), do: Repo.rollback(:invalid_persisted_delivery)

  defp decode_outcome("rate_limited", delay) when is_integer(delay) and delay >= 0 do
    {:rate_limited, delay}
  end

  defp decode_outcome(outcome, nil), do: decode(@outcomes, outcome)
  defp decode_outcome(_, _), do: Repo.rollback(:invalid_persisted_delivery)

  defp decode_slot(nil), do: nil

  defp decode_slot(
         %{
           "frequency" => frequency,
           "opens_at" => first,
           "closes_at" => last,
           "due_at" => due
         } = slot
       )
       when map_size(slot) == 4 and frequency in ["daily", "weekly"] and
              is_integer(first) and is_integer(last) and is_integer(due) and first < last and
              last <= due do
    {decode(@frequencies, frequency),
     %DeliveryWindow{opens_at: first, closes_at: last, due_at: due}}
  end

  defp decode_slot(%{"frequency" => frequency, "due_at" => due} = slot)
       when map_size(slot) == 2 and is_integer(due) do
    {decode(@frequencies, frequency), due}
  end

  defp decode_slot(_), do: Repo.rollback(:invalid_persisted_delivery)

  defp decode(allowed, value) do
    case Map.fetch(allowed, value) do
      {:ok, decoded} -> decoded
      :error -> Repo.rollback(:invalid_persisted_delivery)
    end
  end

  defp transaction(fun) do
    if Repo.in_transaction?(), do: {:error, :nested_transaction}, else: Repo.transaction(fun)
  end

  defp ensure_written({count, nil}, count), do: {:ok, count}
  defp ensure_written(_, _), do: Repo.rollback(:delivery_write_incomplete)

  defp result({:ok, value}), do: value
  defp result({:error, reason}), do: Repo.rollback(reason)

  defp timestamps(row) do
    timestamp = now()
    Map.merge(row, %{inserted_at: timestamp, updated_at: timestamp})
  end

  defp now, do: DateTime.utc_now(:second)
end
