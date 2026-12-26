defmodule GroupherServer.EventHub.Runner do
  @moduledoc """
  运行已经领取的普通监听工作，逐项核对回调结果与当前领取代次。

      锁定领取 -> 组装输入 -> 回调 -> 校验结果 -> 原子确认
  """

  import Ecto.Query

  alias GroupherServer.{EventHub, Repo}
  alias EventHub.{Event, Lease, Listener, Model, Persist, Progress, Registry, WorkItems}

  @doc "校验角色后领取一批，只有确认全部处置才返回成功。"
  def consume(registry, key, partition, limit) do
    with {:ok, listener} <- Registry.listener(registry, key),
         true <- listener.execution in [:runner, :grouped, :handoff],
         {:ok, rows} <- claim_batch(listener, partition, limit) do
      case rows do
        [] -> {:ok, []}
        _ -> run(registry, key, rows)
      end
    else
      false -> {:error, :unsupported_execution}
      error -> error
    end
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
         true <- listener.execution in [:runner, :grouped, :handoff],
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

  defp execute(registry, listener, model, claims) do
    key = Atom.to_string(listener.key)

    result =
      Repo.transact_result(fn ->
        with {:ok, rows} <- Lease.lock_batch(model, key, claims),
             {:ok, inputs} <- inputs(registry, listener, rows),
             {:ok, reports} <- invoke(listener, inputs),
             {:ok, outcomes} <- validate(rows, inputs, reports) do
          settle(outcomes)
        end
      end)

    case result do
      {:error, {:rollback, failure}} ->
        Repo.transact_result(fn ->
          with {:ok, rows} <- Lease.lock_batch(model, key, claims) do
            settle(Enum.map(rows, &{&1, failure}))
          end
        end)

      result ->
        result
    end
  end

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
    by_claim =
      Map.new(reports, fn
        %{claim: claim, result: result} -> {claim, result}
        _ -> {nil, nil}
      end)

    collect(Enum.zip(rows, inputs), fn {row, input} ->
      case Map.get(by_claim, input.claim) do
        {:ok, :completed} = result when is_struct(row, Model.WorkItem) ->
          {:ok, {row, result}}

        {:ok, {:covered, value}} = result
        when is_struct(row, Model.Progress) and is_integer(value) and
               value > row.applied and value <= row.captured_requested ->
          {:ok, {row, result}}

        {:error, {failure_type, reason}} = result
        when failure_type in [:retry, :failed] and is_atom(reason) ->
          {:ok, {row, result}}

        _ ->
          {:error, :invalid_report}
      end
    end)
  end

  defp validate(_, _, _), do: {:error, :invalid_report}

  defp settle([{first, _} | _] = outcomes) do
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
          on: w.id == v.id and w.claim_generation == v.generation,
          where: w.status == :claimed and w.lease_until > fragment("clock_timestamp()"),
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

      {count, updated} = Repo.update_all(confirmation(query, first), [])

      if count == length(outcomes) do
        by_id = Map.new(updated, &{&1.id, &1})
        {:ok, Enum.map(changes, &Map.fetch!(by_id, &1.id))}
      else
        {:error, :stale_claim}
      end
    end
  end

  defp confirmation(query, %Model.WorkItem{}) do
    from([w, v] in query,
      update: [
        set: [
          completed_at:
            fragment(
              "CASE WHEN ? = 'completed' THEN date_trunc('second', clock_timestamp()) END",
              v.status
            )
        ]
      ]
    )
  end

  defp confirmation(query, %Model.Progress{}) do
    from([p, v] in query,
      where: is_nil(v.covered) or (p.applied < v.covered and v.covered <= p.captured_requested),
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
          attempts: fragment("CASE WHEN ? IS NULL THEN ? ELSE 0 END", v.covered, p.attempts),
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
