defmodule GroupherServer.Jobs.InteractionConsume do
  @moduledoc """
  唤醒独立互动消费者，每个角色仅登记一个未结清任务。
  有积压时在同一唤醒内执行有限批次，避免重复调度事务。

      Oban -> CMS.consume_interaction -> 目标批量发布
  """

  use Oban.Worker,
    queue: :interaction_stats,
    max_attempts: 8,
    unique: [period: 60, fields: [:worker, :queue, :args], keys: [:role], states: :incomplete]

  @doc """
  消费已登记角色的有界待办。

  ## Examples

      InteractionConsume.perform(%Oban.Job{args: %{"role" => "stats"}})
  """
  @max_batches 4
  @max_work_ms 1_500

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"role" => role}, queue: queue})
      when role in [
             "stats",
             "preview",
             "analysis",
             "ticket",
             "achievement",
             "notification",
             "search",
             "cache",
             "ticket_repair"
           ] do
    deadline = System.monotonic_time(:millisecond) + @max_work_ms
    consume(String.to_existing_atom(role), queue, @max_batches, deadline)
  end

  def perform(%Oban.Job{args: %{"role" => "retention"}}) do
    GroupherServer.CMS.consume_interaction(:retention)
  end

  defp consume(role, queue, remaining, deadline) do
    case GroupherServer.CMS.consume_interaction(role) do
      {:ok, work} = result ->
        if work_done?(work) and remaining > 1 and
             System.monotonic_time(:millisecond) < deadline and running?(queue) do
          consume(role, queue, remaining - 1, deadline)
        else
          result
        end

      {:error, _reason} = error ->
        error
    end
  end

  defp work_done?(work) when is_integer(work), do: work > 0
  defp work_done?(work) when is_list(work), do: work != []
  defp work_done?(_work), do: false

  defp running?(queue) when is_binary(queue) do
    match?(%{paused: false}, Oban.check_queue(queue: queue))
  end

  defp running?(_queue), do: false
end
