defmodule InteractionA0.P42R.Cost do
  @moduledoc """
  隔离实验的聚合成本取证；不采 SQL 参数或私人载荷。

      Ecto telemetry / 本库 backend PID / 集群 WAL -> 分阶段原始指标 -> 明确采集缺口
  """
  import Ecto.Query
  alias InteractionA0.BackgroundRepo
  @probe_key {__MODULE__, :probe}

  def probe(run) do
    previous = Process.put(@probe_key, true)

    try do
      run.()
    after
      if previous, do: Process.put(@probe_key, previous), else: Process.delete(@probe_key)
    end
  end

  def start do
    if System.get_env("A0_COST") == "1" do
      before = snapshot()
      table = :ets.new(__MODULE__, [:set, :public, write_concurrency: true])
      :ets.insert(table, {:phase, :pressure_and_frontend_drain})
      ref = {__MODULE__, make_ref()}

      events =
        [GroupherServer.Repo, BackgroundRepo, InteractionA0.AnalysisRepo]
        |> Enum.map(fn repo ->
          Keyword.fetch!(repo.config(), :telemetry_prefix) ++ [:query]
        end)
        |> Enum.uniq()

      :ok = :telemetry.attach_many(ref, events, &__MODULE__.record/4, table)
      job_ref = {ref, :jobs}

      :ok =
        :telemetry.attach_many(
          job_ref,
          [[:oban, :job, :start], [:oban, :job, :stop], [:oban, :job, :exception]],
          &__MODULE__.job/4,
          table
        )

      %{
        ref: ref,
        job_ref: job_ref,
        table: table,
        before: before,
        started_us: System.monotonic_time(:microsecond),
        telemetry_events: events
      }
    end
  end

  def phase(nil, _), do: :ok
  def phase(session, value), do: :ets.insert(session.table, {:phase, value})
  def cancel(nil), do: :ok

  def cancel(session) do
    :telemetry.detach(session.ref)
    :telemetry.detach(session.job_ref)
  end

  def finish(nil), do: nil

  def finish(session) do
    :telemetry.detach(session.ref)
    :telemetry.detach(session.job_ref)
    elapsed = System.monotonic_time(:microsecond) - session.started_us

    rows =
      :ets.tab2list(session.table)
      |> Enum.flat_map(fn
        {{phase, repo, role, source, verb}, count, qsum, qn, queuesum, queuen, changed, changedn} ->
          [
            %{
              phase: phase,
              repo: repo,
              role: role,
              source: source,
              verb: verb,
              sql_count: count,
              query_us: if(qn > 0, do: System.convert_time_unit(qsum, :native, :microsecond)),
              query_time_samples: qn,
              queue_us:
                if(queuen > 0, do: System.convert_time_unit(queuesum, :native, :microsecond)),
              queue_time_samples: queuen,
              modified_rows: if(changedn > 0, do: changed),
              modified_row_samples: changedn
            }
          ]

        _ ->
          []
      end)

    :ets.delete(session.table)
    after_sample = snapshot()

    shared_pids =
      Map.keys(session.before.cpu_us) |> Enum.filter(&Map.has_key?(after_sample.cpu_us, &1))

    cpu_delta =
      Enum.sum(Enum.map(shared_pids, &(after_sample.cpu_us[&1] - session.before.cpu_us[&1])))

    %{
      elapsed_us: elapsed,
      sql: rows,
      telemetry_events: session.telemetry_events,
      wal_shared_cluster_delta_bytes: delta(session.before.wal_bytes, after_sample.wal_bytes),
      wal_attribution:
        "shared cluster statistic; includes unrelated services and collector lag; not per-interaction WAL",
      database_session_cpu_us: if(shared_pids == [], do: nil, else: cpu_delta),
      cpu_sample_resolution_per_pid_us: 10_000,
      cpu_quantization_bounds_us:
        if(shared_pids == [],
          do: nil,
          else: %{
            lower: max(0, cpu_delta - length(shared_pids) * 10_000),
            upper: cpu_delta + length(shared_pids) * 10_000
          }
        ),
      cpu_coverage: %{
        start_pids: map_size(session.before.cpu_us),
        end_pids: map_size(after_sample.cpu_us),
        matched_pids: length(shared_pids)
      },
      cpu_attribution:
        "matched backend processes in this test database only; excludes global WAL/checkpoint processes and vanished connections",
      before: session.before,
      after: after_sample,
      missing: [
        "precise lock acquisition and hold duration",
        "total server CPU",
        "production retention/cleanup cost",
        "long-term storage after cleanup",
        "connection occupancy outside query telemetry"
      ]
    }
  end

  @doc false
  def record(_, measurements, metadata, table) do
    unless Process.get(@probe_key) do
      [{:phase, phase}] = :ets.lookup(table, :phase)
      repo = inspect(metadata[:repo])
      source = metadata[:source] || "unattributed-source"

      verb =
        metadata[:query]
        |> to_string()
        |> String.trim_leading()
        |> String.split(~r/\s+/, parts: 2)
        |> hd()
        |> String.upcase()

      role =
        Process.get(:p42_role) ||
          case metadata[:repo] do
            GroupherServer.Repo -> :foreground
            InteractionA0.BackgroundRepo -> :background_scan_or_oban
            _ -> :analysis_unattributed
          end

      key = {phase, repo, role, source, verb}
      qt = measurements[:query_time]
      queue = measurements[:queue_time]

      {modified, known} =
        case metadata[:result] do
          {:ok, %{command: command, num_rows: n}}
          when command in [:insert, :update, :delete] and is_integer(n) ->
            {n, 1}

          _ ->
            {0, 0}
        end

      :ets.update_counter(
        table,
        key,
        [
          {2, 1},
          {3, qt || 0},
          {4, if(is_integer(qt), do: 1, else: 0)},
          {5, queue || 0},
          {6, if(is_integer(queue), do: 1, else: 0)},
          {7, modified},
          {8, known}
        ],
        {key, 0, 0, 0, 0, 0, 0, 0}
      )
    end
  end

  def job([:oban, :job, :start], _, %{job: job}, _) do
    role =
      case List.last(String.split(job.queue, "_")) do
        "dispatch" -> "a0_boundary_dispatch"
        "stats" -> "a0_boundary_stats"
        "preview" -> "a0_boundary_preview"
        _ -> job.queue
      end

    Process.put(:p42_role, role)
  end

  def job([:oban, :job, _], _, _, _), do: Process.delete(:p42_role)
  def job(_, _, _, _), do: :ok

  defp snapshot do
    probe(fn ->
      wal = BackgroundRepo.one(from(w in "pg_stat_wal", select: w.wal_bytes))

      pids =
        BackgroundRepo.all(
          from(a in "pg_stat_activity",
            where: a.datname == fragment("current_database()"),
            select: a.pid
          )
        )

      storage =
        BackgroundRepo.all(
          from(c in "pg_class",
            prefix: "pg_catalog",
            join: n in "pg_namespace",
            prefix: "pg_catalog",
            on: n.oid == c.relnamespace,
            where:
              c.relkind in ["r", "m"] and not like(n.nspname, "pg_%") and
                n.nspname != "information_schema",
            group_by: n.nspname,
            select: %{
              namespace: n.nspname,
              bytes: fragment("SUM(pg_total_relation_size(?))::bigint", c.oid)
            }
          )
        )

      database_bytes =
        BackgroundRepo.one(
          from(d in "pg_stat_database",
            where: d.datname == fragment("current_database()"),
            select: fragment("pg_database_size(?)", d.datname)
          )
        )

      %{
        wal_bytes: integer(wal),
        cpu_us: cpu(pids),
        observed_at: DateTime.utc_now(),
        storage: %{
          database_bytes: database_bytes,
          relations_by_namespace: storage,
          scope:
            "this isolated database physical size; table totals include indexes and TOAST, dead tuples and free space; not live payload or steady-state retention size"
        }
      }
    end)
  rescue
    error ->
      %{
        wal_bytes: nil,
        cpu_us: %{},
        observed_at: DateTime.utc_now(),
        error: inspect(error.__struct__)
      }
  end

  defp integer(%Decimal{} = value), do: Decimal.to_integer(value)
  defp integer(value) when is_integer(value), do: value
  defp integer(_), do: nil

  defp delta(before, after_value) when is_integer(before) and is_integer(after_value),
    do: after_value - before

  defp delta(_, _), do: nil

  defp cpu([]), do: %{}

  defp cpu(pids) do
    case System.cmd("/bin/ps", ["-o", "pid=,time=", "-p", Enum.join(pids, ",")],
           stderr_to_stdout: true
         ) do
      {output, 0} ->
        output
        |> String.split("\n", trim: true)
        |> Enum.flat_map(fn line ->
          case String.split(String.trim(line), ~r/\s+/, parts: 2) do
            [pid, clock] ->
              seconds =
                clock
                |> String.split(":")
                |> Enum.reverse()
                |> Enum.with_index()
                |> Enum.reduce(0.0, fn {part, position}, sum ->
                  {value, ""} = Float.parse(part)
                  sum + value * :math.pow(60, position)
                end)

              [{String.to_integer(pid), round(seconds * 1_000_000)}]

            _ ->
              []
          end
        end)
        |> Map.new()

      _ ->
        %{}
    end
  rescue
    _ -> %{}
  end
end
