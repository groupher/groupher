defmodule GroupherServer.Jobs.EventHubConsume do
  @moduledoc """
  普通监听器的有限唤醒。领取、处理及可靠处置均由 EventHub 负责。

      Oban -> Registry -> 有界领取 -> Runner
  """

  use Oban.Worker,
    queue: :cms_outbox,
    max_attempts: 8,
    unique: [
      period: 60,
      fields: [:worker, :queue, :args],
      keys: [:listener, :partition],
      states: :incomplete
    ]

  alias GroupherServer.EventHub

  @max_batches 4
  @max_work_ms 1_500
  @limit 100

  @doc """
  按当前静态装配执行指定监听器的有限批次。

  ## Examples

      EventHubConsume.perform(%Oban.Job{args: %{"listener" => "notices", "partition" => 0}})
  """
  @impl Oban.Worker
  def perform(job), do: consume(EventHub.registry!(), job)

  @doc false
  def consume(registry, %Oban.Job{
        args: %{"listener" => key, "partition" => partition},
        queue: queue
      })
      when is_binary(key) and is_integer(partition) and partition in 0..2_147_483_647 do
    deadline = System.monotonic_time(:millisecond) + @max_work_ms
    {batches, limit} = if queue == "event_hub_isolated", do: {1, 10}, else: {@max_batches, @limit}
    drain(registry, key, partition, batches, limit, deadline, 0)
  end

  def consume(_, _), do: {:error, :invalid_job}

  defp drain(registry, listener, partition, remaining, limit, deadline, processed) do
    case EventHub.consume(registry, listener, partition, limit) do
      {:ok, []} ->
        {:ok, processed}

      {:ok, results} ->
        count = processed + length(results)

        if remaining > 1 and System.monotonic_time(:millisecond) < deadline do
          drain(registry, listener, partition, remaining - 1, limit, deadline, count)
        else
          {:ok, count}
        end

      error ->
        error
    end
  end
end
