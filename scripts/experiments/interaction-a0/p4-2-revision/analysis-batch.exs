defmodule InteractionA0.P42R.AnalysisBatch do
  @moduledoc """
  隔离实验固定单进程：有界源游标、晚提交 ID 缺口、活跃目标批发现。
  确认仍由原 Analysis ledger 提供，不以游标替代持久化事实。
  """
  use GenServer
  import Ecto.Query
  alias InteractionA0.AnalysisRepo, as: R
  alias InteractionA0.Analysis, as: A
  @batch 500
  @max_gaps 4096
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  def metrics({pid, table}) do
    [{:snapshot, value}] = :ets.lookup(table, :snapshot)
    now = System.monotonic_time(:microsecond)

    Map.merge(Map.delete(value, :pid), %{
      alive: Process.alive?(pid),
      age_us: now - value.updated_us,
      stale: now - value.updated_us > 1_000_000
    })
  end

  defp publish(s) do
    now = System.monotonic_time(:microsecond)
    next = %{s | version: s.version + 1}

    snap =
      Map.drop(next, [:mapping, :targets, :table, :fault])
      |> Map.put(:updated_us, now)
      |> Map.put(:pid, self())

    true = :ets.insert(next.table, {:snapshot, snap})
    next
  end

  @impl true
  def init(opts) do
    mapping = Map.new(opts[:mapping])
    Process.send_after(self(), :tick, 50)

    state = %{
      mapping: mapping,
      targets: Map.values(mapping),
      cursor: opts[:cursor],
      gaps: [],
      ticks: 0,
      handed: 0,
      consumed: 0,
      checkpoints: 0,
      failures: 0,
      consecutive: 0,
      last_failure: nil,
      batches: 0,
      max_batch: 0,
      max_gaps: 0,
      aggregation_batches: 0,
      max_aggregate_batch: 0,
      table: opts[:table],
      fault: opts[:fault],
      version: 0
    }

    {:ok, publish(state)}
  end

  @impl true
  def handle_info(:tick, s) do
    s = %{s | ticks: s.ticks + 1}

    {s, delay} =
      case role(:analysis_scan, fn -> scan(s) end) do
        {:ok, next} ->
          next = publish(next)
          next = role(:analysis_aggregate, fn -> aggregate(next) end)
          {%{next | consecutive: 0}, 50}

        {:error, reason} ->
          retry = s.consecutive + 1

          {%{s | failures: s.failures + 1, consecutive: retry, last_failure: inspect(reason)},
           min(200, 20 * Integer.pow(2, min(4, retry - 1)))}
      end

    Process.send_after(self(), :tick, delay)
    {:noreply, publish(s)}
  end

  defp scan(s) do
    base =
      from(e in "a0_boundary_events",
        select: %{
          row: e.id,
          event: type(e.event_id, Ecto.UUID),
          article: type(e.article_id, Ecto.UUID),
          action: e.action,
          at: type(e.occurred_at, :utc_datetime_usec)
        }
      )

    late =
      if s.gaps == [],
        do: [],
        else: R.all(from(e in base, where: e.id in ^s.gaps, order_by: e.id, limit: @batch))

    fresh =
      R.all(
        from(e in base, where: e.id > ^s.cursor, order_by: e.id, limit: ^(@batch - length(late)))
      )

    {cursor, gaps} =
      Enum.reduce(fresh, {s.cursor, s.gaps -- Enum.map(late, & &1.row)}, fn e, {last, gaps} ->
        if e.row - last > @max_gaps, do: raise("source ID gap exceeds bound")
        missing = if e.row > last + 1, do: Enum.to_list((last + 1)..(e.row - 1)), else: []
        {e.row, gaps ++ missing}
      end)

    if length(gaps) > @max_gaps, do: raise("source gaps exceed bound")
    events = Enum.filter(late ++ fresh, &Map.has_key?(s.mapping, &1.article))

    result =
      if events == [] do
        {:ok, 0}
      else
        role(:analysis_handoff, fn ->
          InteractionA0.P42R.Handoff.append_batch(events, s.mapping,
            before_commit: fn ->
              if s.fault && :atomics.get(s.fault, 1) == 1, do: R.rollback(:injected_handoff)
            end
          )
        end)
      end

    case result do
      {:ok, n} ->
        {:ok,
         %{
           s
           | cursor: cursor,
             gaps: gaps,
             max_gaps: max(s.max_gaps, length(gaps)),
             handed: s.handed + n,
             batches: s.batches + if(n > 0, do: 1, else: 0),
             max_batch: max(s.max_batch, n)
         }}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp aggregate(s) do
    targets =
      R.all(
        from(e in "a0_analysis_events",
          where: not e.consumed and e.target_id in ^s.targets,
          group_by: e.target_id,
          order_by: min(e.id),
          select: e.target_id
        )
      )

    counts =
      Enum.map(targets, fn target ->
        {:ok, n} = A.consume(target, @batch)
        n
      end)

    cutoff = A.hour(DateTime.utc_now())

    due =
      R.all(
        from(p in "a0_analysis_progress",
          where:
            p.target_id in ^s.targets and
              (is_nil(p.published_until) or p.published_until < ^cutoff or p.dirty_from < ^cutoff),
          select: p.target_id
        )
      )

    confirmed =
      role(:analysis_checkpoint, fn ->
        Enum.count(due, fn target ->
          {:ok, next} = A.next_cutoff(target, cutoff)
          match?({:ok, _}, A.checkpoint(target, next))
        end)
      end)

    %{
      s
      | consumed: s.consumed + Enum.sum(counts),
        checkpoints: s.checkpoints + confirmed,
        aggregation_batches: s.aggregation_batches + Enum.count(counts, &(&1 > 0)),
        max_aggregate_batch: max(s.max_aggregate_batch, Enum.max(counts, fn -> 0 end))
    }
  end

  defp role(name, fun) do
    previous = Process.put(:p42_role, name)

    try do
      fun.()
    after
      if previous, do: Process.put(:p42_role, previous), else: Process.delete(:p42_role)
    end
  end
end
