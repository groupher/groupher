defmodule GroupherServer.CMS.Outbox.Dispatcher do
  @moduledoc """
  Hands committed CMS intents to the configured Oban workers in batches.
  The event row lock and the durable flag make the handoff atomic across nodes
  and restarts. Oban owns execution, leases and retries after the handoff.

      Committed CMS command -> Outbox.Dispatcher -> Oban -> registered worker
  """

  use GenServer

  require Logger

  import Ecto.Query

  alias GroupherServer.{CMS, Jobs, Repo}
  alias CMS.Outbox.{Event, PollInterval, WorkerRegistry}

  @batch_size 100
  @poll_ms 250
  @error_backoff_ms 5_000

  @doc "Starts the supervised poller and immediately checks for committed intents."
  def start_link(_opts), do: GenServer.start_link(__MODULE__, [], name: __MODULE__)

  @impl true
  def init([]) do
    send(self(), :dispatch)
    {:ok, @poll_ms}
  end

  @impl true
  def handle_info(:dispatch, empty_delay) do
    {delay, next_empty_delay} =
      case poll() do
        {:ok, @batch_size} ->
          {0, @poll_ms}

        {:ok, 0} ->
          {empty_delay, PollInterval.next_empty(empty_delay)}

        {:ok, _count} ->
          {@poll_ms, @poll_ms}

        {:error, reason} ->
          Logger.error("CMS Outbox batch dispatch failed: #{inspect(reason)}")
          {@error_backoff_ms, @poll_ms}
      end

    Process.send_after(self(), :dispatch, delay)
    {:noreply, next_empty_delay}
  end

  # A positive hint still requires the locked query. A commit after a negative
  # hint remains durable and will be visible to the next poll.
  defp poll do
    if Repo.exists?(due_events()) do
      dispatch()
    else
      {:ok, 0}
    end
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error, RuntimeError] -> {:error, error}
  end

  defp due_events do
    from(event in Event,
      where: event.wakeup_pending and event.available_at <= ^DateTime.utc_now(:second)
    )
  end

  @doc "Queues one bounded batch. A rollback leaves every selected event available to another dispatcher."
  @spec dispatch() :: {:ok, non_neg_integer()} | {:error, term()}
  def dispatch do
    Repo.transact_result(fn ->
      events =
        Repo.all(
          from(event in due_events(),
            order_by: [asc: event.available_at, asc: event.id],
            select: {event.id, event.worker},
            limit: @batch_size,
            lock: "FOR UPDATE SKIP LOCKED"
          )
        )

      {valid, invalid} =
        Enum.split_with(events, fn {_id, worker} ->
          match?({:ok, _module}, WorkerRegistry.worker_for(worker))
        end)

      with {:ok, count} <- enqueue(valid) do
        {:ok, count + fail_invalid(invalid)}
      end
    end)
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error, RuntimeError] -> {:error, error}
  end

  defp enqueue([]), do: {:ok, 0}

  defp enqueue(events) do
    with {:ok, changesets} <- jobs_for(events),
         jobs when is_list(jobs) <- Oban.insert_all(Enum.reverse(changesets)),
         true <- length(jobs) == length(events) do
      ids = Enum.map(events, &elem(&1, 0))

      {count, _} =
        Repo.update_all(from(event in Event, where: event.id in ^ids),
          set: [wakeup_pending: false]
        )

      {:ok, count}
    else
      {:error, _reason} = error -> error
      _ -> {:error, :outbox_wakeup_batch_incomplete}
    end
  end

  defp fail_invalid([]), do: 0

  defp fail_invalid(events) do
    ids = Enum.map(events, &elem(&1, 0))
    now = DateTime.utc_now(:second)

    {count, _} =
      Repo.update_all(from(event in Event, where: event.id in ^ids),
        set: [
          status: :failed,
          wakeup_pending: false,
          last_error_code: "outbox_worker_invalid",
          last_error_at: now,
          locked_at: nil,
          locked_by: nil,
          updated_at: now
        ],
        inc: [failure_generation: 1]
      )

    count
  end

  defp jobs_for(events) do
    Enum.reduce_while(events, {:ok, []}, fn {id, worker}, {:ok, jobs} ->
      with {:ok, module} <- WorkerRegistry.worker_for(worker),
           {:ok, job} <- Jobs.outbox_new(module, %{event_id: id}) do
        {:cont, {:ok, [job | jobs]}}
      else
        _ -> {:halt, {:error, {:outbox_worker_invalid, id}}}
      end
    end)
  end
end
