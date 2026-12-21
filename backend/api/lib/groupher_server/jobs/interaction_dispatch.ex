defmodule GroupherServer.Jobs.InteractionDispatch do
  @moduledoc """
  唤醒有界的可靠互动派发批次；有工作时有限续领，减少积压恢复的调度空档。

      持久源事件 -> Oban -> CMS.dispatch_interaction_events
  """

  use Oban.Worker,
    queue: :interaction_dispatch,
    max_attempts: 8,
    unique: [period: 60, fields: [:worker, :queue], states: :incomplete]

  @doc """
  派发已提交的可靠来源。

  ## Examples

      InteractionDispatch.perform(%Oban.Job{})
  """
  @max_batches 4
  @max_work_ms 1_500

  @impl Oban.Worker
  def perform(%Oban.Job{queue: queue}) do
    deadline = System.monotonic_time(:millisecond) + @max_work_ms
    dispatch(queue, @max_batches, deadline)
  end

  defp dispatch(queue, remaining, deadline) do
    case GroupherServer.CMS.dispatch_interaction_events() do
      {:ok, count} = result when count > 0 ->
        if remaining > 1 and System.monotonic_time(:millisecond) < deadline and running?(queue) do
          dispatch(queue, remaining - 1, deadline)
        else
          result
        end

      result ->
        result
    end
  end

  defp running?(queue) when is_binary(queue) do
    match?(%{paused: false}, Oban.check_queue(queue: queue))
  end

  defp running?(_queue), do: false
end
