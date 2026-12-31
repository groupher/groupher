defmodule GroupherServer.EventHub.Runner do
  @moduledoc """
  运行已经领取的普通监听工作，逐项核对回调结果与当前领取代次。

      锁定领取 -> 组装输入 -> 回调 -> 校验结果 -> 原子确认
  """

  import Ecto.Query

  alias GroupherServer.{EventHub, Repo}

  alias EventHub.{
    Event,
    Lease,
    Listener,
    Model,
    Persist,
    Progress,
    Publication,
    Registry,
    WorkItems
  }

  @doc "校验角色后领取一批，只有确认全部处置才返回成功。"
  def consume(registry, key, partition, limit) do
    with {:ok, listener} <- Registry.listener(registry, key),
         true <- listener.execution in [:runner, :grouped, :handoff, :external] do
      consume_batch(registry, listener, partition, limit)
    else
      false -> {:error, :unsupported_execution}
      error -> error
    end
  end

  defp consume_batch(registry, %{execution: :grouped} = listener, partition, limit) do
    if Repo.in_transaction?() do
      {:error, :transaction_owner_required}
    else
      started = System.monotonic_time()

      result =
        Publication.transact(
          fn ->
            with {:ok, rows} <- lock_group(listener, partition, limit) do
              case rows do
                [] -> {:ok, []}
                _ -> execute_group(registry, listener, rows)
              end
            end
          end,
          wake: true
        )

      committed =
        case result do
          {:error, {:failed_group, rows, failure}} ->
            Repo.transact_result(fn ->
              with {:ok, current} <- Lease.recheck_group(rows) do
                settle(Enum.map(current, &{prepare(&1), failure}), :short)
              end
            end)

          other ->
            other
        end

      signal(listener, committed, started)
      committed
    end
  end

  # 网络等待不能占用其他尚未执行的领取租约。
  defp consume_batch(registry, %{execution: :external} = listener, partition, limit)
       when is_integer(limit) and limit in 1..100 do
    consume_leases(registry, listener, partition, 1)
  end

  defp consume_batch(_, %{execution: :external}, _, _), do: {:error, :invalid_limit}

  defp consume_batch(registry, listener, partition, limit) do
    consume_leases(registry, listener, partition, limit)
  end

  defp consume_leases(registry, listener, partition, limit) do
    with {:ok, rows} <- claim_batch(listener, partition, limit) do
      case rows do
        [] -> {:ok, []}
        _ -> run(registry, listener.key, rows)
      end
    end
  end

  defp lock_group(%{work: :work_item, key: key}, partition, limit) do
    WorkItems.lock_group(Atom.to_string(key), partition, limit)
  end

  defp lock_group(%{work: :progress, key: key}, 0, limit) do
    Progress.lock_group(Atom.to_string(key), limit)
  end

  defp lock_group(_, _, _), do: {:error, :invalid_partition}

  defp execute_group(registry, listener, rows) do
    prepared = Enum.map(rows, &prepare/1)

    with {:ok, inputs} <- inputs(registry, listener, prepared),
         {:ok, reports} <- invoke(listener, inputs),
         {:ok, outcomes} <- validate(prepared, inputs, reports) do
      settle(outcomes, :short)
    else
      {:error, {:rollback, failure}} -> {:error, {:failed_group, rows, failure}}
      error -> error
    end
  end

  defp prepare(%Model.WorkItem{} = row) do
    %{row | claim_generation: row.claim_generation + 1, attempts: row.attempts + 1}
  end

  defp prepare(%Model.Progress{} = row) do
    %{
      row
      | claim_generation: row.claim_generation + 1,
        attempts: row.attempts + 1,
        captured_requested: row.requested
    }
  end

  defp claim_batch(%{work: :work_item, key: key}, partition, limit) do
    WorkItems.claim_batch(Atom.to_string(key), partition, limit)
  end

  defp claim_batch(%{work: :progress, key: key}, 0, limit) do
    Progress.claim_batch(Atom.to_string(key), limit)
  end

  defp claim_batch(_, _, _), do: {:error, :invalid_partition}

  @doc "单条处理逐项提交，批处理以一组为事务边界。"
  def run(registry, key, claims) when is_list(claims) and length(claims) in 1..100 do
    with false <- Repo.in_transaction?(),
         {:ok, listener} <- Registry.listener(registry, key),
         true <- listener.execution in [:runner, :handoff, :external],
         {:ok, model} <- model(listener.work, claims) do
      groups = if listener.mode == :each, do: Enum.map(claims, &[&1]), else: [claims]

      Enum.reduce_while(groups, {:ok, []}, fn group, {:ok, acc} ->
        case execute(registry, listener, model, group) do
          {:ok, results} -> {:cont, {:ok, Enum.reverse(results, acc)}}
          error -> {:halt, error}
        end
      end)
      |> case do
        {:ok, results} -> {:ok, Enum.reverse(results)}
        error -> error
      end
    else
      true -> {:error, :transaction_owner_required}
      false -> {:error, :unsupported_execution}
      error -> error
    end
  end

  def run(_, _, _), do: {:error, :invalid_claims}

  defp model(work, claims) do
    model = if work == :progress, do: Model.Progress, else: Model.WorkItem

    if Enum.all?(claims, fn claim ->
         is_struct(claim, model) and is_binary(claim.id) and byte_size(claim.id) == 36 and
           Ecto.UUID.cast(claim.id) == {:ok, claim.id} and is_integer(claim.claim_generation) and
           claim.claim_generation in 1..9_223_372_036_854_775_807
       end) and length(Enum.uniq_by(claims, & &1.id)) == length(claims) do
      {:ok, model}
    else
      {:error, :invalid_claims}
    end
  end

  # 外部交付只在两次短事务之间执行。租约过期或响应丢失时由原事件重投，
  # 远端使用稳定身份去重，旧领取代次不能确认新的工作。
  defp execute(registry, %{execution: :external} = listener, model, claims) do
    key = Atom.to_string(listener.key)
    started = System.monotonic_time()

    prepared =
      Repo.transact_result(fn ->
        with {:ok, rows} <- Lease.lock_batch(model, key, claims),
             {:ok, inputs} <- inputs(registry, listener, rows) do
          {:ok, {rows, inputs}}
        end
      end)

    result =
      with {:ok, {rows, inputs}} <- prepared,
           {:ok, reports} <- invoke_external(listener, inputs),
           {:ok, outcomes} <- validate(rows, inputs, reports) do
        Repo.transact_result(fn ->
          with {:ok, _} <- Lease.lock_batch(model, key, claims) do
            settle(outcomes, :lease)
          end
        end)
      end

    signal(listener, result, started)
    result
  end

  defp execute(registry, listener, model, claims) do
    key = Atom.to_string(listener.key)
    started = System.monotonic_time()

    result =
      Publication.transact(
        fn ->
          with {:ok, rows} <- Lease.lock_batch(model, key, claims),
               {:ok, inputs} <- inputs(registry, listener, rows),
               {:ok, reports} <- invoke(listener, inputs),
               {:ok, outcomes} <- validate(rows, inputs, reports),
               {:ok, :verified} <- verify_handoff(listener, inputs, outcomes) do
            settle(outcomes, :lease)
          end
        end,
        wake: true
      )

    committed =
      case result do
        {:error, {:rollback, failure}} ->
          Repo.transact_result(fn ->
            with {:ok, rows} <- Lease.lock_batch(model, key, claims) do
              settle(Enum.map(rows, &{&1, failure}), :lease)
            end
          end)

        result ->
          result
      end

    signal(listener, committed, started)
    committed
  end

  defp signal(listener, {:ok, [_ | _] = rows}, started) do
    if Application.get_env(:groupher_server, :event_hub_signals, false) do
      :telemetry.execute(
        [:groupher_server, :event_hub, :execute],
        %{
          duration: System.monotonic_time() - started,
          completed: Enum.count(rows, &(&1.status == :completed)),
          advanced: Enum.count(rows, &advanced?/1),
          caught_up: Enum.count(rows, &(advanced?(&1) and &1.requested == &1.applied)),
          deferred: Enum.count(rows, &(&1.status == :pending and not is_nil(&1.last_error_code))),
          isolated: Enum.count(rows, &(&1.status == :failed))
        },
        %{listener: listener.key, work: listener.work}
      )
    end
  end

  defp signal(_, _, _), do: nil

  defp advanced?(%Model.Progress{status: :pending, last_error_code: nil}), do: true
  defp advanced?(_), do: false

  defp inputs(registry, %{work: :work_item} = listener, rows) do
    ids = Enum.map(rows, & &1.event_id)

    sources =
      Repo.all(from(e in Model.Event, where: e.id in ^ids and e.dispatch_status == :dispatched))

    events = Map.new(sources, &{&1.id, &1})

    collect(rows, fn row ->
      with %{handoff: %{"listeners" => listeners}} = record <- events[row.event_id],
           %{"items" => keys} <- listeners[row.listener_key],
           true <- row.item_key in keys,
           {:ok, contract} <- Registry.event(registry, record.type, record.payload_version),
           true <- listener.key in contract.listeners,
           {:ok, routes} <- Registry.routes(registry, contract),
           true <- routes == record.expected_routes,
           {:ok, event} <- Persist.runtime_event(contract, record) do
        meta = %{Event.callback_meta(event) | item_key: row.item_key}
        {:ok, %{event: event, meta: meta, claim: claim(row)}}
      else
        _ -> {:error, :invalid_source}
      end
    end)
  end

  defp inputs(_, %{work: :progress}, rows) do
    collect(rows, fn row ->
      with {:ok, ["target", name, parts]} <- Jason.decode(row.target_key),
           {:ok, target} <- Listener.target({String.to_existing_atom(name), parts}) do
        {:ok, %{target: target, claim: Map.put(claim(row), :requested, row.captured_requested)}}
      else
        _ -> {:error, :invalid_target}
      end
    end)
  rescue
    ArgumentError -> {:error, :invalid_target}
  end

  defp claim(row), do: %{identity: row.id, generation: row.claim_generation}

  defp invoke_external(listener, [input] = inputs) do
    case invoke(listener, inputs) do
      {:error, {:rollback, failure}} -> {:ok, [%{claim: input.claim, result: failure}]}
      result -> result
    end
  end

  defp invoke(%{mode: :batch, module: module}, inputs) do
    case module.handle_batch(inputs) do
      {:ok, reports} when is_list(reports) ->
        {:ok, reports}

      {:error, {failure_type, _}} = failure when failure_type in [:retry, :failed] ->
        {:error, {:rollback, failure}}

      _ ->
        {:error, :invalid_report}
    end
  end

  defp invoke(%{mode: :each, module: module}, [input]) do
    result =
      case input do
        %{event: event, meta: meta} -> module.handle(event, meta)
        %{target: target, claim: claim} -> module.handle(target, claim)
      end

    case result do
      {:error, {failure_type, _}} when failure_type in [:retry, :failed] ->
        {:error, {:rollback, result}}

      _ ->
        {:ok, [%{claim: input.claim, result: result}]}
    end
  end

  defp validate(rows, inputs, reports) when length(reports) == length(rows) do
    with {:ok, associated} <- Listener.correlate(inputs, reports) do
      collect(Enum.zip(rows, associated), fn {row, {_input, result}} ->
        case result do
          {:ok, :completed} = result when is_struct(row, Model.WorkItem) ->
            {:ok, {row, result}}

          {:ok, {:covered, value}} = result
          when is_struct(row, Model.Progress) ->
            case Listener.coverage(row.applied, row.captured_requested, row.requested, value) do
              {:ok, :valid} -> {:ok, {row, result}}
              _ -> {:error, :invalid_report}
            end

          {:error, {failure_type, reason}} = result
          when failure_type in [:retry, :failed] and is_atom(reason) ->
            {:ok, {row, result}}

          _ ->
            {:error, :invalid_report}
        end
      end)
    end
  end

  defp validate(_, _, _), do: {:error, :invalid_report}

  defp verify_handoff(%{execution: :handoff, module: module}, inputs, outcomes) do
    verified =
      Enum.zip(inputs, outcomes)
      |> Enum.all?(fn
        {%{event: event, meta: meta}, {_, {:ok, :completed}}} ->
          module.verify_handoff(event, meta) == {:ok, :registered}

        {_, {_, {:error, _}}} ->
          true
      end)

    if verified, do: {:ok, :verified}, else: {:error, :handoff_unverified}
  end

  defp verify_handoff(_, _, _), do: {:ok, :verified}

  defp settle([{first, _} | _] = outcomes, strategy) do
    with {:ok, changes} <- collect(outcomes, &change/1) do
      types = %{
        id: Ecto.UUID,
        generation: :integer,
        status: :string,
        reason: :string,
        delay: :integer,
        covered: :integer
      }

      query =
        from(w in first.__struct__,
          join: v in values(changes, types),
          on: w.id == v.id,
          update: [
            set: [
              lease_until: nil,
              status: fragment("?", v.status),
              last_error_code: v.reason,
              updated_at: fragment("date_trunc('second', clock_timestamp())"),
              available_at:
                fragment(
                  "CASE WHEN ? > 0 THEN date_trunc('second', clock_timestamp()) + ? * interval '1 second' ELSE ? END",
                  v.delay,
                  v.delay,
                  w.available_at
                ),
              failure_generation:
                fragment(
                  "CASE WHEN ? = 'failed' THEN ? + 1 ELSE ? END",
                  v.status,
                  w.failure_generation,
                  w.failure_generation
                )
            ]
          ],
          select: w
        )

      query = query |> generation(strategy) |> confirmation(first, strategy)
      {count, updated} = Repo.update_all(query, [])

      if count == length(outcomes) do
        by_id = Map.new(updated, &{&1.id, &1})
        {:ok, Enum.map(changes, &Map.fetch!(by_id, &1.id))}
      else
        {:error, :stale_claim}
      end
    end
  end

  defp generation(query, :lease) do
    from([w, v] in query,
      where:
        w.claim_generation == v.generation and w.status == :claimed and
          w.lease_until > fragment("clock_timestamp()")
    )
  end

  defp generation(query, :short) do
    from([w, v] in query,
      where:
        w.claim_generation + 1 == v.generation and
          (w.status == :pending or
             (w.status == :claimed and w.lease_until <= fragment("clock_timestamp()"))),
      update: [set: [claim_generation: v.generation]]
    )
  end

  defp confirmation(query, %Model.WorkItem{}, strategy) do
    increment = if strategy == :short, do: 1, else: 0

    from([w, v] in query,
      update: [
        set: [
          attempts: fragment("? + ?", w.attempts, ^increment),
          completed_at:
            fragment(
              "CASE WHEN ? = 'completed' THEN date_trunc('second', clock_timestamp()) END",
              v.status
            )
        ]
      ]
    )
  end

  defp confirmation(query, %Model.Progress{}, strategy) do
    increment = if strategy == :short, do: 1, else: 0

    from([p, v] in query,
      where:
        is_nil(v.covered) or
          (p.applied < v.covered and v.covered <= p.requested and
             (^increment == 1 or v.covered <= p.captured_requested)),
      update: [
        set: [
          captured_requested: nil,
          applied: fragment("coalesce(?, ?)", v.covered, p.applied),
          oldest_pending_at:
            fragment(
              "CASE WHEN ? = ? THEN NULL ELSE ? END",
              v.covered,
              p.requested,
              p.oldest_pending_at
            ),
          attempts:
            fragment(
              "CASE WHEN ? IS NULL THEN ? + ? ELSE 0 END",
              v.covered,
              p.attempts,
              ^increment
            ),
          last_applied_at:
            fragment(
              "CASE WHEN ? IS NULL THEN ? ELSE date_trunc('second', clock_timestamp()) END",
              v.covered,
              p.last_applied_at
            )
        ]
      ]
    )
  end

  defp change({row, result}) do
    base = %{
      id: row.id,
      generation: row.claim_generation,
      status: "pending",
      reason: nil,
      delay: 0,
      covered: nil
    }

    case result do
      {:ok, :completed} ->
        {:ok, %{base | status: "completed"}}

      {:ok, {:covered, value}} ->
        {:ok, %{base | covered: value}}

      {:error, {failure_type, reason}} ->
        with {:ok, code} <- Lease.failure_code(reason) do
          if failure_type == :failed or row.attempts >= 8 do
            {:ok, %{base | reason: code, status: "failed"}}
          else
            {:ok, %{base | reason: code, delay: 2 ** row.attempts + :rand.uniform(3)}}
          end
        end
    end
  end

  defp collect(list, fun) do
    Enum.reduce_while(list, {:ok, []}, fn item, {:ok, acc} ->
      case fun.(item) do
        {:ok, value} -> {:cont, {:ok, [value | acc]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, values} -> {:ok, Enum.reverse(values)}
      error -> error
    end
  end
end
