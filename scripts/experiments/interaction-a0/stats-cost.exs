defmodule InteractionA0.StatsCost do
  @moduledoc """
  独立发布成本采集。CPU 为发布 backend 的 OS 采样区间；WAL 为共享集群上界。
  锁与连接时间来自调用边界，不伪称精确的服务端锁时刻。
  """
  import Ecto.Query
  alias GroupherServer.Repo
  alias InteractionA0.{BackgroundRepo, Stats}

  def measure(target, batch, strategy) do
    pids =
      BackgroundRepo.all(
        from(a in "pg_stat_activity",
          where: a.datname == fragment("current_database()"),
          select: a.pid
        )
      )

    cpu_before = cpu(pids)
    lsn = wal_lsn()
    admitted = now()

    row =
      Repo.checkout(fn ->
        checkout = now()

        pid =
          Repo.one!(
            from(a in "pg_stat_activity",
              where: a.pid == fragment("pg_backend_pid()"),
              select: a.pid
            )
          )

        probe_done = now()
        owner = self()
        ref = make_ref()
        Process.put(ref, [])

        :telemetry.attach(
          ref,
          Repo.config()[:telemetry_prefix] ++ [:query],
          fn _, m, meta, _ ->
            if self() == owner do
              Process.put(ref, [
                {m, Map.take(meta, [:source, :result, :query])} | Process.get(ref, [])
              ])
            end
          end,
          nil
        )

        try do
          started = now()

          result =
            Stats.publish(target, batch, strategy,
              before_lock: fn -> Process.put({ref, :before_lock}, now()) end,
              locked: fn -> Process.put({ref, :locked}, now()) end,
              before_commit: fn -> Process.put({ref, :before_commit}, now()) end
            )

          finished = now()
          queries = Process.get(ref)

          changed =
            for {_, %{result: {:ok, %{command: c, num_rows: n}}}} <- queries,
                c in [:insert, :update, :delete],
                do: n

          query_times = for {m, _} <- queries, is_integer(m[:query_time]), do: m[:query_time]
          queue_times = for {m, _} <- queries, is_integer(m[:queue_time]), do: m[:queue_time]

          %{
            result: inspect(result),
            backend_pid: pid,
            checkout_wait_us: checkout - admitted,
            checkout_entered_us: checkout,
            pid_probe_us: probe_done - checkout,
            connection_occupied_lower_us: finished - checkout,
            publication_us: finished - started,
            lock_statement_upper_us:
              Process.get({ref, :locked}) - Process.get({ref, :before_lock}),
            hold_lower_us: Process.get({ref, :before_commit}) - Process.get({ref, :locked}),
            hold_upper_us: finished - Process.get({ref, :before_lock}),
            sql_count: length(queries),
            modified_rows: Enum.sum(changed),
            query_us: if(query_times != [], do: Enum.sum(Enum.map(query_times, &native/1))),
            query_time_samples: length(query_times),
            queue_us: if(queue_times != [], do: Enum.sum(Enum.map(queue_times, &native/1))),
            queue_time_samples: length(queue_times),
            sql_sources:
              Enum.frequencies_by(queries, fn {_, m} ->
                {m[:source],
                 m[:query]
                 |> to_string()
                 |> String.trim()
                 |> String.split()
                 |> hd()
                 |> String.upcase()}
              end)
              |> Enum.map(fn {{s, v}, n} -> %{source: s, verb: v, count: n} end)
          }
        after
          :telemetry.detach(ref)

          for key <- [ref, {ref, :before_lock}, {ref, :locked}, {ref, :before_commit}],
              do: Process.delete(key)
        end
      end)

    returned = now()
    cpu_after = cpu(pids)

    delta =
      if Map.has_key?(cpu_before, row.backend_pid) and Map.has_key?(cpu_after, row.backend_pid),
        do: cpu_after[row.backend_pid] - cpu_before[row.backend_pid]

    row
    |> Map.delete(:checkout_entered_us)
    |> Map.merge(%{
      connection_occupied_upper_us: returned - row.checkout_entered_us,
      shared_wal_interval_bytes: wal_diff(lsn),
      cpu_observed_delta_us: delta,
      cpu_lower_us: if(delta, do: max(0, delta - 10_000 - row.pid_probe_us)),
      cpu_upper_us: if(delta, do: delta + 10_000),
      cpu_resolution_us: 10_000
    })
  end

  def plans(target, size, actual_batch, batch, strategy) do
    affected = for a <- (size + 1)..(size + actual_batch), do: a * 17

    active =
      if strategy == :rebuild, do: for(a <- 1..(size + actual_batch), do: a * 17), else: affected

    facts = from(f in "a0_facts", where: f.target_id == ^target and f.active == true)

    facts =
      if strategy == :incremental,
        do: from(f in facts, where: f.actor_id in ^affected),
        else: facts

    fact_read = from(f in facts, select: type(f.actor_id, :integer))

    events =
      from(e in "a0_events",
        where: e.target_id == ^target and e.done == false,
        order_by: e.id,
        limit: ^batch,
        select: %{id: e.id, actor: e.actor_id},
        lock: "FOR UPDATE"
      )

    bitmap =
      if strategy == :rebuild do
        dynamic([s], fragment("rb64_build(?::bigint[])", ^active))
      else
        dynamic(
          [s],
          fragment(
            "(? - rb64_build(?::bigint[])) | rb64_build(?::bigint[])",
            s.user_ids,
            ^[],
            ^active
          )
        )
      end

    update =
      from(s in "a0_stats",
        where: s.target_id == ^target,
        update: [set: [user_ids: ^bitmap, revision: 2]]
      )

    # The enclosing transaction rolls every plan back together. Ecto's default
    # per-explain rollback would poison that transaction after the first plan.
    opts = [analyze: true, buffers: true, format: :map, wrap_in_transaction: false]

    {:error, {:plans, plans}} =
      Repo.transaction(fn ->
        plans = %{
          fact_read: explain(:all, fact_read, opts),
          event_claim: explain(:all, events, opts),
          bitmap_update: explain(:update_all, update, opts)
        }

        Repo.rollback({:plans, plans})
      end)

    plans
  end

  defp explain(operation, query, opts) do
    {:ok, plan} = Ecto.Adapters.SQL.explain(Repo, operation, query, opts)
    plan
  end

  defp now, do: System.monotonic_time(:microsecond)
  defp native(n), do: System.convert_time_unit(n, :native, :microsecond)

  defp wal_lsn do
    BackgroundRepo.one(
      from(w in "pg_stat_wal", select: fragment("pg_current_wal_insert_lsn()::text"))
    )
  end

  defp wal_diff(before) do
    BackgroundRepo.one(
      from(w in "pg_stat_wal",
        select:
          fragment(
            "pg_wal_lsn_diff(pg_current_wal_insert_lsn(), ?::text::pg_lsn)::bigint",
            ^before
          )
      )
    )
  end

  defp cpu(pids) do
    case System.cmd("/bin/ps", ["-o", "pid=,time=", "-p", Enum.join(pids, ",")],
           stderr_to_stdout: true
         ) do
      {text, 0} ->
        text
        |> String.split("\n", trim: true)
        |> Map.new(fn line ->
          [pid, time] = String.split(String.trim(line), ~r/\s+/, parts: 2)

          value =
            time
            |> String.split(":")
            |> Enum.reverse()
            |> Enum.with_index()
            |> Enum.reduce(0.0, fn {part, i}, n ->
              {v, ""} = Float.parse(part)
              n + v * :math.pow(60, i)
            end)

          {String.to_integer(pid), round(value * 1_000_000)}
        end)

      _ ->
        %{}
    end
  end
end
