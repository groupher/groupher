defmodule InteractionA0.AnalysisStorage do
  @moduledoc "Analysis 归档隔离取证：物理分配、SQL 遥测与本测试库 backend CPU。"
  import Ecto.Query
  alias InteractionA0.AnalysisRepo, as: Repo
  @tables ~w(a0_analysis_hours a0_analysis_archived_hours a0_analysis_checkpoints)

  def snapshot do
    sizes =
      Repo.all(
        from(c in "pg_class",
          prefix: "pg_catalog",
          join: n in "pg_namespace",
          prefix: "pg_catalog",
          on: n.oid == c.relnamespace,
          where: n.nspname == "public" and c.relname in ^@tables,
          select: %{
            table: c.relname,
            heap_bytes: fragment("pg_relation_size(?)", c.oid),
            table_bytes: fragment("pg_table_size(?)", c.oid),
            index_bytes: fragment("pg_indexes_size(?)", c.oid),
            total_bytes: fragment("pg_total_relation_size(?)", c.oid),
            toast_bytes:
              fragment(
                "CASE WHEN ? = 0 THEN 0 ELSE pg_total_relation_size(?) END",
                c.reltoastrelid,
                c.reltoastrelid
              )
          }
        )
      )

    pids =
      Repo.all(
        from(a in "pg_stat_activity",
          where:
            a.datname == fragment("current_database()") and a.backend_type == "client backend",
          select: a.pid
        )
      )

    wal = Repo.one(from(w in "pg_stat_wal", select: w.wal_bytes))

    %{
      at: DateTime.utc_now(),
      relations: sizes,
      cpu_us: cpu(pids),
      wal_cluster_bytes: if(is_struct(wal, Decimal), do: Decimal.to_integer(wal), else: wal)
    }
  end

  def measure(phase, run) do
    before = snapshot()
    tab = :ets.new(__MODULE__, [:set, :public])
    ref = {__MODULE__, make_ref()}

    :ok =
      :telemetry.attach(
        ref,
        [:interaction_a0, :analysis_storage, :query],
        &__MODULE__.record/4,
        tab
      )

    started = System.monotonic_time(:microsecond)

    try do
      value = run.()
      elapsed = System.monotonic_time(:microsecond) - started
      :telemetry.detach(ref)
      after_sample = snapshot()
      shared = Map.keys(before.cpu_us) |> Enum.filter(&Map.has_key?(after_sample.cpu_us, &1))

      queries =
        for {{source, verb}, count, qsum, qn, queue, queuen, modified, mn} <- :ets.tab2list(tab) do
          %{
            source: source,
            verb: verb,
            count: count,
            query_us: if(qn > 0, do: System.convert_time_unit(qsum, :native, :microsecond)),
            query_samples: qn,
            queue_us: if(queuen > 0, do: System.convert_time_unit(queue, :native, :microsecond)),
            queue_samples: queuen,
            modified_rows: if(mn > 0, do: modified),
            modified_samples: mn
          }
        end

      {value,
       %{
         phase: phase,
         elapsed_us: elapsed,
         before: before,
         after: after_sample,
         sql_count: Enum.sum(Enum.map(queries, & &1.count)),
         queries: queries,
         matched_cpu_us:
           if(shared != [],
             do: Enum.sum(Enum.map(shared, &(after_sample.cpu_us[&1] - before.cpu_us[&1])))
           ),
         matched_pids: shared,
         cpu_resolution_us_per_pid: 10_000,
         cpu_quantization_bound_us: length(shared) * 10_000,
         wal_shared_cluster_delta: after_sample.wal_cluster_bytes - before.wal_cluster_bytes
       }}
    after
      :telemetry.detach(ref)
      :ets.delete(tab)
    end
  end

  def record(_, measures, metadata, tab) do
    verb =
      metadata.query
      |> to_string()
      |> String.trim_leading()
      |> String.split(~r/\s+/, parts: 2)
      |> hd()

    qt = measures[:query_time]
    queue = measures[:queue_time]

    {changed, known} =
      case metadata[:result] do
        {:ok, %{command: command, num_rows: n}} when command in [:insert, :update, :delete] ->
          {n, 1}

        _ ->
          {0, 0}
      end

    key = {metadata[:source] || "transaction-or-unattributed", verb}

    :ets.update_counter(
      tab,
      key,
      [
        {2, 1},
        {3, qt || 0},
        {4, if(is_integer(qt), do: 1, else: 0)},
        {5, queue || 0},
        {6, if(is_integer(queue), do: 1, else: 0)},
        {7, changed},
        {8, known}
      ],
      {key, 0, 0, 0, 0, 0, 0, 0}
    )
  end

  defp cpu([]), do: %{}

  defp cpu(pids) do
    case System.cmd("/bin/ps", ["-o", "pid=,time=", "-p", Enum.join(pids, ",")]) do
      {output, 0} ->
        output
        |> String.split("\n", trim: true)
        |> Map.new(fn row ->
          [pid, time] = String.split(String.trim(row), ~r/\s+/, parts: 2)

          seconds =
            time
            |> String.split(":")
            |> Enum.reverse()
            |> Enum.with_index()
            |> Enum.reduce(0.0, fn {s, i}, acc ->
              {n, ""} = Float.parse(s)
              acc + n * :math.pow(60, i)
            end)

          {String.to_integer(pid), round(seconds * 1_000_000)}
        end)

      _ ->
        %{}
    end
  end
end
