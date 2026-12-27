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
  @progress ~w(search cache ticket_repair)

  @doc "按专用工作类别获取限量领取，冻结领取时可确认的请求代次。"
  def claim(kind, role, limit) do
    with {:ok, _} <- InteractionProtocol.registry(),
         {:ok, queue} <- queue(kind, role, limit),
         {:ok, rows} <- queue.claim(role, limit) do
      {:ok, Enum.map(rows, &input/1)}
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

  @doc "分析事务已锁住原工作后，按领取身份核对所有有效交付和终止结果。"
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
