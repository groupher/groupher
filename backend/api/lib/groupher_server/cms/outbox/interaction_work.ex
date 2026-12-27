defmodule GroupherServer.CMS.Outbox.InteractionWork do
  @moduledoc """
  隔离协议把专用领取映射为公共工作身份，仍由原队列持有租约、失败和清理。

      专用领取 -> 领域事务锁 -> 覆盖校验 -> 原批量确认

  业务调用方在同一事务内交付后确认。Stats 与 Preview 的专用批量发布保持原入口。
  """

  alias GroupherServer.{CMS, EventHub, Repo}
  alias CMS.Interactions.Model.{ConsumerProgress, ConsumerTodo}

  alias CMS.Outbox.{
    InteractionProgress,
    InteractionProtocol,
    InteractionQueue,
    InteractionRecovery,
    InteractionRetention
  }

  @target ~w(consumer target_type target_ref type emotion scope_ref)a
  @todos ~w(analysis ticket achievement notification)
  @progress ~w(search cache preview ticket_repair)

  @doc "按专用工作类别获取限量领取，冻结领取时可确认的请求代次。"
  def claim(kind, role, limit) do
    with {:ok, _} <- InteractionProtocol.registry(),
         {:ok, queue} <- queue(kind, role, limit),
         {:ok, rows} <- queue.claim(role, limit) do
      {:ok, Enum.map(rows, &input/1)}
    end
  end

  @doc "从同一专用队列恢复过期领取后领取一批原工作。"
  def take(kind, role, recovery_limit, claim_limit) do
    case InteractionProtocol.registry() do
      {:ok, _} ->
        with {:ok, _} <- recover(kind, role, recovery_limit),
             {:ok, inputs} <- claim(kind, role, claim_limit) do
          {:ok, Enum.map(inputs, & &1.row)}
        end

      {:error, :event_hub_disabled} ->
        with {:ok, queue} <- queue(kind, role, recovery_limit),
             {:ok, _} <- queue.recover(role, recovery_limit) do
          queue.claim(role, claim_limit)
        end

      {:error, _} = error ->
        error
    end
  end

  @doc "在既有领域事务内核对同一批次的真实身份、代次和结果。"
  def confirm(inputs, reports) when is_list(inputs) and length(inputs) in 1..500 do
    with {:ok, _} <- InteractionProtocol.registry(),
         true <- Repo.in_transaction?(),
         {:ok, results} <- EventHub.correlate(inputs, reports) do
      persist(results)
    else
      false -> {:error, :transaction_required}
      error -> error
    end
  end

  def confirm(_, _), do: {:error, :invalid_interaction_batch}

  @doc "领域事务已锁住原工作后，按领取身份核对所有有效交付和终止结果。"
  def complete_locked(current, valid, terminated) do
    with true <- Repo.in_transaction?(),
         {:ok, _} <- check_results(current, valid, terminated),
         {:ok, confirmed} <- InteractionQueue.confirm_batch(valid, :done),
         {:ok, ended} <- InteractionQueue.confirm_batch(terminated, :terminated) do
      {:ok, confirmed + ended}
    else
      false -> {:error, :transaction_required}
      error -> error
    end
  end

  defp check_results(current, valid, terminated) do
    case InteractionProtocol.registry() do
      {:ok, _} ->
        inputs = Enum.map(current, &input/1)

        reports =
          Enum.map(valid ++ terminated, &%{claim: input(&1).claim, result: {:ok, :completed}})

        EventHub.correlate(inputs, reports)

      {:error, :event_hub_disabled} ->
        {:ok, :current}

      {:error, _} = error ->
        error
    end
  end

  @doc "按原领取身份核对已覆盖的 Progress 代次，持久化仍由领域批次负责。"
  def check_progress(pairs) do
    case InteractionProtocol.registry() do
      {:ok, _} ->
        # Preview and repair capture current work while holding its lock. Cache
        # supplies the original row twice because its external effect is unlocked.
        inputs = Enum.map(pairs, fn {_captured, current} -> input(current) end)

        reports =
          Enum.map(pairs, fn {_captured, current} ->
            %{claim: input(current).claim, result: {:ok, {:covered, current.requested}}}
          end)

        with {:ok, _} <- EventHub.correlate(inputs, reports) do
          pairs
          |> Enum.reduce_while({:ok, :valid}, fn {captured, current}, _ ->
            case verify_progress(captured, current) do
              {:ok, :valid} = result -> {:cont, result}
              {:error, _} = error -> {:halt, error}
            end
          end)
        end

      {:error, :event_hub_disabled} ->
        {:ok, :current}

      {:error, _} = error ->
        error
    end
  end

  defp verify_progress(captured, current) do
    if captured.id == current.id and captured.claim_generation == current.claim_generation and
         captured.requested <= current.requested and
         Map.take(captured, @target) == Map.take(current, @target) do
      EventHub.coverage(current.applied, current.requested, current.requested, current.requested)
    else
      {:error, :invalid_interaction_claim}
    end
  end

  @doc "核对 Stats 持有行锁的待办和实际 UPDATE RETURNING 结果。"
  def check_stats_results(todos, returned) do
    case InteractionProtocol.registry() do
      {:ok, _} ->
        inputs = Enum.map(todos, &%{claim: stats_identity(&1)})

        reports =
          Enum.map(returned, fn row ->
            %{claim: stats_identity(row), result: {:ok, :completed}}
          end)

        EventHub.correlate(inputs, reports)

      {:error, :event_hub_disabled} ->
        {:ok, :current}

      {:error, _} = error ->
        error
    end
  end

  defp stats_identity(row), do: %{identity: Integer.to_string(row.id), generation: row.generation}

  @doc "只恢复已经过期的专用领取，旧代次立即失效。"
  def recover(kind, role, limit) do
    with {:ok, _} <- InteractionProtocol.registry(),
         {:ok, queue} <- queue(kind, role, limit) do
      queue.recover(role, limit)
    end
  end

  @doc "原权限检查、失败代次及重投凭据继续由专用恢复事务维护。"
  def retry(kind, id, generation, actor, reason) do
    with {:ok, _} <- InteractionProtocol.registry() do
      InteractionRecovery.retry(kind, id, generation, actor, reason)
    end
  end

  @doc "沿用原留存窗口和依赖保护，默认禁用清理。"
  def prune(now, limit) when limit in 1..500 do
    with {:ok, _} <- InteractionProtocol.registry() do
      InteractionRetention.prune(now, limit)
    end
  end

  defp queue(:todo, role, limit) when role in @todos and limit in 1..500 do
    {:ok, InteractionQueue}
  end

  defp queue(:progress, role, limit) when role in @progress and limit in 1..25 do
    {:ok, InteractionProgress}
  end

  defp queue(_, _, _), do: {:error, :invalid_interaction_role}

  defp input(%ConsumerTodo{} = row) do
    %{claim: %{identity: Integer.to_string(row.id), generation: row.generation}, row: row}
  end

  defp input(%ConsumerProgress{} = row) do
    claim = %{
      identity: Integer.to_string(row.id),
      generation: row.claim_generation,
      requested: row.requested
    }

    %{claim: claim, row: row}
  end

  defp persist([{%{row: %ConsumerTodo{}}, _} | _] = results) do
    with true <-
           Enum.all?(results, fn
             {%{row: %ConsumerTodo{} = row} = input, {:ok, :completed}} -> input == input(row)
             _ -> false
           end),
         rows = Enum.map(results, fn {input, _} -> input.row end),
         {:ok, locked} <- InteractionQueue.lock_batch(rows),
         true <- Enum.sort_by(rows, & &1.id) == locked do
      InteractionQueue.confirm_batch(locked, :done)
    else
      false -> {:error, :invalid_interaction_claim}
      error -> error
    end
  end

  defp persist([{%{row: %ConsumerProgress{} = row} = input, {:ok, {:covered, covered}}}]) do
    with true <- input == input(row),
         {:ok, current} <- InteractionProgress.lock(row),
         true <- Map.take(current, @target) == Map.take(row, @target),
         {:ok, :valid} <-
           EventHub.coverage(current.applied, row.requested, current.requested, covered) do
      InteractionProgress.confirm(row, covered)
    else
      false -> {:error, :invalid_interaction_claim}
      error -> error
    end
  end

  defp persist(_), do: {:error, :invalid_interaction_report}
end
