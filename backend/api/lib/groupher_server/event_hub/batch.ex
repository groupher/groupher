defmodule GroupherServer.EventHub.Batch do
  @moduledoc """
  普通事件的有界批量交接。单条坏来源在独立事务中复核和隔离。

      锁定来源 -> 校验实际去向 -> 批量登记 -> 逐来源确认
  """

  import Ecto.Query

  alias GroupherServer.{EventHub, Repo}
  alias EventHub.{Handoff, Model, Progress, WorkItems}

  @test_build Application.compile_env(:groupher_server, :env) == :test
  @max_destinations 1024
  @max_evidence_bytes 262_144

  @doc "以到期时间和 ID 排序取一批，从锁定来源的声明推导全部去向。"
  def dispatch(registry, limit) when is_integer(limit) and limit in 1..100 do
    if Repo.in_transaction?() do
      {:error, :transaction_owner_required}
    else
      started = System.monotonic_time()

      result =
        case Repo.transact_result(fn -> transfer(registry, limit) end) do
          {:error, {:invalid_source, id}} -> isolate(registry, id)
          result -> result
        end

      signal(result, started)
      result
    end
  rescue
    _ in [DBConnection.ConnectionError, Postgrex.Error] -> {:error, :dispatch_unavailable}
  end

  def dispatch(_, _), do: {:error, :invalid_batch}

  defp transfer(registry, limit) do
    events = dispatch_scope(registry)

    sources =
      Repo.all(
        from(e in events,
          where:
            e.dispatch_status == :pending and e.available_at <= fragment("statement_timestamp()"),
          order_by: [e.available_at, e.id],
          limit: ^limit,
          lock: "FOR UPDATE SKIP LOCKED",
          select:
            {e, type(fragment("date_trunc('second', statement_timestamp())"), :utc_datetime)}
        )
      )

    case sources do
      [] ->
        {:ok, %{dispatched: [], isolated: []}}

      [{_, now} | _] ->
        with {:ok, plans} <- plans(sources, registry),
             {:ok, receipts} <- register(plans, now) do
          confirm(receipts, now)
        end
    end
  end

  # 同库显式多装配仅避开其他装配声明的类型，未知事件仍走原失败处理。
  if @test_build do
    defp dispatch_scope(%{event_names: own}) do
      assemblies = Application.get_env(:groupher_server, :event_hub_test_assemblies, [])

      if own in assemblies and length(assemblies) > 1 do
        declared = assemblies |> Enum.flat_map(&Map.keys/1) |> Enum.uniq()
        foreign = declared -- Map.keys(own)
        from(e in Model.Event, where: e.type not in ^foreign)
      else
        Model.Event
      end
    end
  else
    defp dispatch_scope(_), do: Model.Event
  end

  defp plans(sources, registry) do
    result =
      Enum.reduce_while(sources, {[], 0, 0}, fn {event, _}, {acc, count, bytes} ->
        case Handoff.plan(registry, event, %{}) do
          {:ok, {destinations, added, size}} ->
            if count + added <= @max_destinations and bytes + size <= @max_evidence_bytes do
              {:cont, {[{event.id, destinations} | acc], count + added, bytes + size}}
            else
              {:halt, {acc, count, bytes}}
            end

          {:error, _} ->
            {:halt, {:error, {:invalid_source, event.id}}}
        end
      end)

    case result do
      {entries, _, _} -> {:ok, Enum.reverse(entries)}
      error -> error
    end
  end

  defp register(plans, now) do
    work =
      for {id, destinations} <- plans,
          {listener, {:items, keys}} <- destinations,
          key <- keys do
        {listener, id, key}
      end

    targets =
      for {_, destinations} <- plans,
          {listener, {:progress, target}} <- destinations do
        {listener, target}
      end

    counts = Enum.frequencies(targets)

    with {:ok, _} <- WorkItems.batch_register(work, now),
         {:ok, last} <- Progress.batch_request(counts, now) do
      starts = Map.new(last, fn {key, value} -> {key, value - Map.fetch!(counts, key)} end)
      {receipts, ^last} = Enum.map_reduce(plans, starts, &receipt/2)
      {:ok, receipts}
    end
  end

  defp receipt({id, []}, cursors), do: {%{id: id, handoff: %{"unused" => true}}, cursors}

  defp receipt({id, destinations}, cursors) do
    {entries, cursors} =
      Enum.map_reduce(destinations, cursors, fn
        {listener, {:items, keys}}, current ->
          {{listener, %{"items" => keys}}, current}

        {listener, {:progress, target}}, current ->
          key = {listener, target}
          requested = Map.fetch!(current, key) + 1
          entry = %{"target" => target, "requested" => requested}
          {{listener, entry}, Map.put(current, key, requested)}
      end)

    {%{id: id, handoff: %{"listeners" => Map.new(entries)}}, cursors}
  end

  defp confirm(receipts, now) do
    types = %{id: Ecto.UUID, handoff: :map}

    query =
      from(e in Model.Event,
        join: v in values(receipts, types),
        on: e.id == v.id,
        where: e.dispatch_status == :pending,
        update: [
          set: [
            dispatch_status: :dispatched,
            handoff: v.handoff,
            dispatched_at: ^now,
            last_error_code: nil
          ],
          inc: [attempts: 1]
        ],
        select: e.id
      )

    {_, confirmed} = Repo.update_all(query, [])
    ids = Enum.map(receipts, & &1.id)

    if Enum.sort(confirmed) == Enum.sort(ids) do
      {:ok, outcome(ids, receipts)}
    else
      {:error, :incomplete_handoff}
    end
  end

  defp isolate(registry, id) do
    case Handoff.recheck(registry, id, %{}) do
      {:ok, {:isolated, reason}} ->
        {:ok, %{dispatched: [], isolated: [{id, Atom.to_string(reason)}]}}

      {:ok, {:replayed, _}} ->
        {:ok, %{dispatched: [], isolated: []}}

      {:ok, evidence} ->
        {:ok, outcome([id], [%{handoff: evidence}])}

      {:error, _} = error ->
        error
    end
  end

  defp outcome(ids, receipts) do
    counts =
      for receipt <- receipts,
          {_, destination} <- Map.get(receipt.handoff, "listeners", %{}),
          reduce: %{work_items: 0, progress_requests: 0} do
        counts ->
          case destination do
            %{"items" => items} -> %{counts | work_items: counts.work_items + length(items)}
            %{"requested" => _} -> %{counts | progress_requests: counts.progress_requests + 1}
          end
      end

    Map.merge(counts, %{dispatched: ids, isolated: []})
  end

  defp signal({:ok, batch}, started) do
    if Application.get_env(:groupher_server, :event_hub_signals, false) and
         (batch.dispatched != [] or batch.isolated != []) do
      :telemetry.execute(
        [:groupher_server, :event_hub, :dispatch],
        %{
          duration: System.monotonic_time() - started,
          dispatched: length(batch.dispatched),
          isolated: length(batch.isolated),
          work_items: Map.get(batch, :work_items, 0),
          progress_requests: Map.get(batch, :progress_requests, 0)
        },
        %{}
      )
    end
  end

  defp signal(_, _), do: nil
end
