defmodule GroupherServer.EventHub.Handoff do
  @moduledoc """
  单事件原子交接，保存实际去向和合并请求代次。

      来源锁 -> 校验路由与子键 -> 全量登记 -> 来源确认
  """

  import Ecto.Query

  alias GroupherServer.{EventHub, Repo}
  alias EventHub.{Listener, Model, Persist, Progress, Registry, WorkItems}

  @doc "在事务内确认无监听事实已经交给原传输。"
  def settle_source_only(registry, event_id) do
    with true <- Repo.in_transaction?(),
         %Model.Event{} = event <-
           Repo.one(from(e in Model.Event, where: e.id == ^event_id, lock: "FOR UPDATE")),
         {:ok, contract} <- Registry.event(registry, event.type, event.payload_version),
         {:ok, %{"unused_reason" => reason} = expected} <- Registry.routes(registry, contract),
         true <- is_binary(reason) and expected == event.expected_routes do
      settle_unused(event)
    else
      _ -> {:error, :invalid_source_only_handoff}
    end
  end

  @doc "锁定全部来源并逐条核对登记路由，已交接的来源保持原时间和尝试次数。"
  def settle_source_only_batch(_, []), do: {:ok, :dispatched}

  def settle_source_only_batch(registry, ids) when is_list(ids) do
    with true <- Repo.in_transaction?(),
         events <-
           Repo.all(
             from(e in Model.Event, where: e.id in ^ids, order_by: e.id, lock: "FOR UPDATE")
           ),
         true <- length(events) == length(ids),
         true <- Enum.all?(events, &valid_unused?(registry, &1)) do
      pending = for event <- events, event.dispatch_status == :pending, do: event.id
      settle_pending(pending)
    else
      _ -> {:error, :invalid_source_only_handoff}
    end
  end

  defp valid_unused?(registry, event) do
    with {:ok, contract} <- Registry.event(registry, event.type, event.payload_version),
         {:ok, %{"unused_reason" => reason} = expected} <- Registry.routes(registry, contract) do
      is_binary(reason) and expected == event.expected_routes and
        (event.dispatch_status == :pending or
           match?(%{dispatch_status: :dispatched, handoff: %{"unused" => true}}, event))
    else
      _ -> false
    end
  end

  defp settle_pending([]), do: {:ok, :dispatched}

  defp settle_pending(ids) do
    now = DateTime.utc_now(:second)
    query = from(e in Model.Event, where: e.id in ^ids and e.dispatch_status == :pending)

    case Repo.update_all(query,
           set: [
             dispatch_status: :dispatched,
             handoff: %{"unused" => true},
             dispatched_at: now,
             updated_at: now,
             last_error_code: nil
           ],
           inc: [attempts: 1]
         ) do
      {count, _} when count == length(ids) -> {:ok, :dispatched}
      _ -> {:error, :invalid_source_only_handoff}
    end
  end

  defp settle_unused(%{dispatch_status: :dispatched, handoff: %{"unused" => true}}) do
    {:ok, :dispatched}
  end

  defp settle_unused(%{dispatch_status: :pending} = event) do
    event
    |> Ecto.Changeset.change(
      dispatch_status: :dispatched,
      handoff: %{"unused" => true},
      dispatched_at: DateTime.utc_now(:second),
      attempts: event.attempts + 1,
      last_error_code: nil
    )
    |> Repo.update()
  end

  defp settle_unused(_), do: {:error, :invalid_source_only_handoff}

  @doc "按到期顺序扫描未交接来源。ID 只用于同一时间的稳定排序。"
  def due(limit) when is_integer(limit) and limit in 1..500 do
    query =
      from(e in Model.Event,
        where:
          e.dispatch_status == :pending and e.available_at <= fragment("statement_timestamp()"),
        order_by: [e.available_at, e.id],
        limit: ^limit,
        select: e.id
      )

    {:ok, Repo.all(query)}
  end

  def due(_), do: {:error, :invalid_limit}

  @doc "单事件交接。items 只接受已登记逐项监听器的有界目标或范围键。"
  def handoff(registry, event_id, items) when is_map(items) do
    case Ecto.UUID.cast(event_id) do
      {:ok, id} when byte_size(event_id) == 36 -> transact(registry, id, items)
      _ -> {:error, :invalid_event_id}
    end
  end

  def handoff(_, _, _), do: {:error, :invalid_items}

  defp transact(registry, event_id, items) do
    case recheck(registry, event_id, items) do
      {:ok, {:isolated, reason}} -> {:error, reason}
      {:ok, {:replayed, evidence}} -> {:ok, evidence}
      result -> result
    end
  end

  @doc false
  def recheck(registry, event_id, items) do
    Repo.transact_result(fn -> locked_handoff(registry, event_id, items) end)
  end

  defp locked_handoff(registry, event_id, items) do
    query =
      from(e in Model.Event,
        where: e.id == ^event_id,
        lock: "FOR UPDATE",
        select: {e, type(fragment("date_trunc('second', clock_timestamp())"), :utc_datetime)}
      )

    case Repo.one(query) do
      nil ->
        {:error, :unknown_event_id}

      {%{dispatch_status: :dispatched, handoff: evidence}, _} ->
        {:ok, {:replayed, evidence}}

      {%{dispatch_status: :failed}, _} ->
        {:error, :dispatch_failed}

      {record, now} ->
        if DateTime.compare(record.available_at, now) == :gt do
          {:error, :not_due}
        else
          handoff_pending(registry, record, items, now)
        end
    end
  end

  defp handoff_pending(registry, record, items, now) do
    case plan(registry, record, items) do
      {:ok, {plan, _, _}} ->
        with {:ok, evidence} <- register(plan, record.id, now) do
          record
          |> Ecto.Changeset.change(
            dispatch_status: :dispatched,
            handoff: evidence,
            dispatched_at: now,
            attempts: record.attempts + 1,
            last_error_code: nil
          )
          |> Repo.update()
          |> case do
            {:ok, _} -> {:ok, evidence}
            {:error, reason} -> {:error, reason}
          end
        end

      {:error, reason} ->
        changes = [
          dispatch_status: :failed,
          attempts: record.attempts + 1,
          failure_generation: record.failure_generation + 1,
          last_error_code: Atom.to_string(reason)
        ]

        with {:ok, _} <- Repo.update(Ecto.Changeset.change(record, changes)) do
          {:ok, {:isolated, reason}}
        end
    end
  end

  @doc false
  def plan(registry, record, items) when is_map(items) do
    with {:ok, contract} <- Registry.event(registry, record.type, record.payload_version),
         {:ok, routes} <- Registry.routes(registry, contract),
         true <- routes == record.expected_routes,
         {:ok, event} <- Persist.runtime_event(contract, record),
         true <- Map.keys(items) -- contract.listeners == [],
         {:ok, destinations} <- destinations(registry, contract.listeners, event, items),
         {:ok, plan} <- bounded(destinations) do
      {:ok, plan}
    else
      false -> {:error, :invalid_route}
      {:error, reason} -> {:error, reason}
    end
  end

  def plan(_, _, _), do: {:error, :invalid_items}

  defp destinations(registry, keys, event, items) do
    Enum.reduce_while(keys, {:ok, []}, fn key, {:ok, acc} ->
      with {:ok, listener} <- Registry.listener(registry, key),
           {:ok, work} <- destination(listener, event, Map.get(items, key, :default)) do
        {:cont, {:ok, [{Atom.to_string(key), work} | acc]}}
      else
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, entries} -> {:ok, Enum.reverse(entries)}
      error -> error
    end
  end

  defp destination(%{expanded: true, module: module}, event, :default) do
    item_keys(module.work_keys(event))
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error] -> reraise error, __STACKTRACE__
    _ -> {:error, :invalid_items}
  end

  defp destination(%{expanded: true}, _, _), do: {:error, :invalid_items}

  defp destination(%{work: :work_item}, _, :default), do: {:ok, {:items, ["main"]}}

  defp destination(%{work: :work_item}, _, items), do: item_keys(items)

  defp destination(%{work: :progress, module: module}, event, :default) do
    case target_key(:target, module.merge_key(event)) do
      nil -> {:error, :invalid_target}
      key -> {:ok, {:progress, key}}
    end
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error] -> reraise error, __STACKTRACE__
    _ -> {:error, :invalid_target}
  end

  defp destination(_, _, _), do: {:error, :invalid_items}

  defp item_keys(items) when is_list(items) and length(items) in 1..64 do
    keys = Enum.map(items, &item_key/1)

    if nil in keys or length(Enum.uniq(keys)) != length(keys) do
      {:error, :invalid_items}
    else
      {:ok, {:items, Enum.sort(keys)}}
    end
  end

  defp item_keys(_), do: {:error, :invalid_items}

  defp item_key({item_type, target}) when item_type in [:target, :scope] do
    target_key(item_type, target)
  end

  defp item_key(_), do: nil

  defp target_key(item_type, target) do
    with {:ok, {type, parts}} <- Listener.target(target),
         true <- byte_size(Atom.to_string(type)) <= 128,
         key = Jason.encode!([item_type, type, parts]),
         true <- byte_size(key) <= 1536 do
      key
    else
      _ -> nil
    end
  end

  # 预留 bigint 最大代次的编码长度，在任何写入之前核对总量。
  defp bounded(destinations) do
    {count, bytes} = size(destinations)

    cond do
      count > 256 -> {:error, :too_many_items}
      bytes > 16_384 -> {:error, :handoff_too_large}
      true -> {:ok, {destinations, count, bytes}}
    end
  end

  defp size(destinations) do
    preview =
      Map.new(destinations, fn
        {key, {:items, items}} ->
          {key, %{"items" => items}}

        {key, {:progress, target}} ->
          {key, %{"target" => target, "requested" => 9_223_372_036_854_775_807}}
      end)

    count =
      Enum.reduce(destinations, 0, fn
        {_, {:items, items}}, total -> total + length(items)
        {_, {:progress, _}}, total -> total + 1
      end)

    {count, byte_size(Jason.encode!(%{"listeners" => preview}))}
  end

  defp register([], _, _), do: {:ok, %{"unused" => true}}

  defp register(plan, event_id, now) do
    result =
      Enum.reduce_while(plan, {:ok, %{}}, fn {listener, work}, {:ok, evidence} ->
        registration =
          case work do
            {:items, keys} -> WorkItems.register(event_id, listener, keys, now)
            {:progress, target} -> Progress.request(listener, target, now)
          end

        case registration do
          {:ok, receipt} -> {:cont, {:ok, Map.put(evidence, listener, receipt)}}
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)

    case result do
      {:ok, evidence} -> {:ok, %{"listeners" => evidence}}
      error -> error
    end
  end
end
