defmodule GroupherServer.Messaging.DeliverySchedule do
  @moduledoc """
  MSG5.a 隔离排期。调用方提供稳定 Delivery ID、当前依据修订和已计算的 UTC 到期点。
  调用方须在同一串行化边界读回并提交转换结果；本模块没有存储或发送入口。

      eligible Delivery -> due claim -> frozen attempt -> first-call gate or reconciliation
  """

  alias GroupherServer.Messaging
  alias Messaging.{DeliveryAttempt, DeliveryMessage, DeliveryWindow}

  defstruct items: %{}, attempts: %{}

  @frequencies [:immediate, :daily, :weekly]

  @doc """
  按当前有效依据重排同一个项目。空依据取消排期；已冻结项目只能对账。
  目标由收件人 ID、单调递增的地址修订及披露类型标识。
  """
  def plan(%__MODULE__{} = schedule, id, revision, {recipient, address, disclosure} = route, due)
      when is_integer(id) and id > 0 and is_integer(revision) and revision > 0 and
             is_integer(recipient) and recipient > 0 and is_integer(address) and address > 0 and
             disclosure in [:public, :private] and is_map(due) do
    case Map.get(schedule.items, id) do
      %{attempt: identity} when not is_nil(identity) ->
        {:error, :frozen}

      %{revision: current} when current >= revision ->
        {:error, :stale_plan}

      %{route: {previous_recipient, previous_address, _}}
      when previous_recipient != recipient or previous_address > address ->
        {:error, :invalid_route}

      _previous ->
        if valid_due?(due) do
          slot = Enum.find_value(@frequencies, &slot(due, &1))

          item = %{
            revision: revision,
            route: route,
            slot: slot,
            owner: nil,
            attempt: nil,
            eligibility: :planned
          }

          {:ok, %{schedule | items: Map.put(schedule.items, id, item)}}
        else
          {:error, :invalid_plan}
        end
    end
  end

  def plan(%__MODULE__{}, _id, _revision, _route, _due), do: {:error, :invalid_plan}

  @doc """
  领取一组到期项目。仅同目标、披露和窗口可组包；即时只允许单项。
  领取凭据含每项排期修订，任何重排都会作废旧领取。
  """
  def claim(%__MODULE__{} = schedule, ids, owner, now, true)
      when length(ids) > 0 and is_binary(owner) and byte_size(owner) > 0 and is_integer(now) do
    rows = Map.take(schedule.items, ids)

    if map_size(rows) == length(ids) and claimable?(rows, now) do
      revisions = Map.new(rows, fn {id, item} -> {id, item.revision} end)

      items =
        Map.merge(
          schedule.items,
          Map.new(rows, fn {id, item} -> {id, %{item | owner: owner}} end)
        )

      {:ok, {%{schedule | items: items}, %{owner: owner, revisions: revisions}}}
    else
      {:error, :not_claimable}
    end
  end

  def claim(%__MODULE__{}, _ids, _owner, _now, _enabled), do: {:error, :not_claimable}

  @doc """
  原子冻结整组和不可变尝试，不保留可变预组包。
  `current` 是冻结提交边界核验的逐项有效修订，缺证或过期时不冻结。
  领取归逐项目所有；冻结时只组合仍属于该执行者的兼容项目。
  """
  def freeze(%__MODULE__{} = schedule, claim, identity, request_ref, current) do
    freeze_package(schedule, claim, identity, request_ref, current, {nil, %{}})
  end

  @doc """
  冻结前按当前逐项目证据分流。失效或待核验项目退出本次领取，
  只有合格项目冻结。空包只提交分流结果，不生成 Attempt。
  """
  def freeze_checked(
        %__MODULE__{} = schedule,
        %{owner: owner, revisions: revisions} = claim,
        {:email, account, key, _generation} = identity,
        request_ref,
        %{channel_enabled: true, now: now, proofs: proofs} = current
      )
      when is_map(revisions) and is_integer(now) and is_map(proofs) do
    rows = Map.take(schedule.items, Map.keys(revisions))

    case validate_claim(schedule, {account, key}, rows, owner, revisions, now) do
      {:ok, :claimed} ->
        outcomes = Map.new(rows, fn {id, item} -> {id, checked_reason(item, proofs[id])} end)
        freeze_eligible(schedule, claim, identity, request_ref, current, rows, outcomes)

      {:error, _} = error ->
        error
    end
  end

  def freeze_checked(%__MODULE__{}, _claim, _identity, _request_ref, _current) do
    {:error, :stale_claim}
  end

  defp freeze_package(
         %__MODULE__{} = schedule,
         %{owner: owner, revisions: revisions},
         {:email, account, key, _generation} = identity,
         request_ref,
         %{channel_enabled: true, revisions: current, now: now},
         {message, continuity}
       )
       when is_map(revisions) and revisions == current and is_integer(now) do
    request_key = {account, key}
    ids = Enum.sort(Map.keys(revisions))
    rows = Map.take(schedule.items, ids)

    with {:ok, attempt} <- DeliveryAttempt.freeze(identity, ids, owner, request_ref),
         {:ok, :claimed} <- validate_claim(schedule, request_key, rows, owner, revisions, now) do
      attempt = %{attempt | message: message, continuity: continuity}
      frozen = Map.new(rows, fn {id, item} -> {id, %{item | attempt: identity}} end)
      attempts = Map.put(schedule.attempts, request_key, attempt)
      {:ok, {%{schedule | items: Map.merge(schedule.items, frozen), attempts: attempts}, attempt}}
    end
  end

  defp freeze_package(_schedule, _claim, _identity, _request_ref, _current, _message) do
    {:error, :stale_claim}
  end

  defp checked_reason(
         %{revision: revision},
         %{revision: revision, reasons: reasons, continuity: epoch}
       )
       when is_integer(epoch) and epoch > 0 do
    DeliveryMessage.reason(reasons)
  end

  defp checked_reason(_item, _proof), do: {:error, :deferred}

  defp freeze_eligible(schedule, claim, identity, request_ref, current, rows, outcomes) do
    eligible = for {id, {:ok, reason}} <- Enum.sort(outcomes), do: {id, reason}

    withdrawn =
      for {id, {:error, status}} <- outcomes, into: %{} do
        {id, %{rows[id] | owner: nil, slot: nil, eligibility: status}}
      end

    schedule = %{schedule | items: Map.merge(schedule.items, withdrawn)}

    case eligible do
      [] ->
        {:ok, {schedule, %{attempt: nil, outcomes: outcomes}}}

      [{first, _reason} | _rest] ->
        {_recipient, _address, disclosure} = rows[first].route
        {:email, _account, key, _generation} = identity
        {ids, reasons} = Enum.unzip(eligible)
        revisions = Map.take(claim.revisions, ids)
        continuity = Map.new(ids, &{&1, current.proofs[&1].continuity})

        with {:ok, message} <- DeliveryMessage.build(disclosure, key, reasons),
             {:ok, {frozen, attempt}} <-
               freeze_package(
                 schedule,
                 %{claim | revisions: revisions},
                 identity,
                 request_ref,
                 %{channel_enabled: true, revisions: revisions, now: current.now},
                 {message, continuity}
               ) do
          {:ok, {frozen, %{attempt: attempt, outcomes: outcomes}}}
        end
    end
  end

  @doc """
  只领取冻结请求的首次调用。关闭渠道或任一地址修订变化时整包只对账。
  复核实际候选请求引用及连续性修订；授权或披露中断后恢复也不能沿用旧请求。
  调用窗口与当前资格须在实际调用边界核验，不能缓存领取结果供暂停后执行。
  """
  def start(
        %__MODULE__{} = schedule,
        {:email, account, key, _generation} = identity,
        %{owner: _, routes: routes, continuity: continuity} = current
      ) do
    request_key = {account, key}

    case Map.get(schedule.attempts, request_key) do
      %DeliveryAttempt{identity: ^identity, continuity: ^continuity} = attempt ->
        rows = Map.take(schedule.items, attempt.items)
        owned = for {id, %{attempt: ^identity, route: route}} <- rows, into: %{}, do: {id, route}

        if map_size(owned) == length(attempt.items) and owned == routes do
          case DeliveryAttempt.start(
                 attempt,
                 Map.merge(current, %{identity: identity, items: attempt.items})
               ) do
            {:ok, started} ->
              {:ok,
               {%{schedule | attempts: Map.put(schedule.attempts, request_key, started)}, started}}

            {:error, _} = error ->
              error
          end
        else
          {:error, :reconcile_only}
        end

      _attempt ->
        {:error, :reconcile_only}
    end
  end

  def start(%__MODULE__{}, _identity, _current), do: {:error, :reconcile_only}

  defp slot(due, frequency) do
    case Map.fetch(due, frequency) do
      {:ok, time} -> {frequency, time}
      :error -> nil
    end
  end

  defp valid_due?(due) do
    Enum.all?(due, fn {frequency, time} -> valid_slot?(frequency, time) end)
  end

  defp valid_slot?(frequency, time) when frequency in @frequencies and is_integer(time), do: true

  defp valid_slot?(frequency, %DeliveryWindow{opens_at: first, closes_at: last, due_at: due})
       when frequency in [:daily, :weekly] and is_integer(first) and is_integer(last) and
              is_integer(due) do
    first < last and last <= due
  end

  defp valid_slot?(_frequency, _time), do: false

  @doc """
  仅按原尝试对账。此切片不调度已释放项目。
  """
  def observe(%__MODULE__{} = schedule, {{:email, account, key, _generation}, _result} = event) do
    request_key = {account, key}

    case Map.fetch(schedule.attempts, request_key) do
      {:ok, attempt} ->
        case DeliveryAttempt.observe(attempt, event) do
          {:ok, updated} ->
            {:ok, %{schedule | attempts: Map.put(schedule.attempts, request_key, updated)}}

          {:error, _} = error ->
            error
        end

      :error ->
        {:error, :attempt_mismatch}
    end
  end

  def observe(%__MODULE__{}, _event), do: {:error, :attempt_mismatch}

  defp claimable?(rows, now) do
    compatible?(rows, now) and
      Enum.all?(rows, fn {_id, item} ->
        is_nil(item.owner) and is_nil(item.attempt)
      end)
  end

  defp compatible?(rows, now) do
    case Enum.map(rows, fn {_id, item} -> {item.route, item.slot} end) do
      [{_, {:immediate, due}}] ->
        due <= now

      [{_, {frequency, due}} = first | rest] when frequency in [:daily, :weekly] ->
        due_second(due) <= now and Enum.all?(rest, &(&1 == first))

      _rows ->
        false
    end
  end

  defp due_second(%DeliveryWindow{due_at: due}), do: due
  defp due_second(due) when is_integer(due), do: due

  defp validate_claim(schedule, request_key, rows, owner, revisions, now) do
    if not Map.has_key?(schedule.attempts, request_key) and
         map_size(rows) == map_size(revisions) and compatible?(rows, now) and
         Enum.all?(rows, fn {id, item} ->
           is_nil(item.attempt) and item.owner == owner and item.revision == revisions[id]
         end) do
      {:ok, :claimed}
    else
      {:error, :stale_claim}
    end
  end
end
