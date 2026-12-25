defmodule InteractionA0.AnalysisRepo do
  use Ecto.Repo, otp_app: :groupher_server, adapter: Ecto.Adapters.Postgres
end

defmodule InteractionA0.AnalysisMigration do
  use Ecto.Migration

  def change do
    create table(:a0_analysis_progress, primary_key: false) do
      add(:target_id, :bigint, primary_key: true)
      add(:generation, :bigint, null: false, default: 0)
      add(:anchor_hour, :bigint, null: false)
      add(:anchor_total, :bigint, null: false, default: 0)
      add(:dirty_from, :bigint)
      add(:published_until, :bigint)
      add(:calculating_until, :bigint)
    end

    create table(:a0_analysis_events) do
      add(:event_id, :uuid, null: false)
      add(:target_id, :bigint, null: false)
      add(:hour, :bigint, null: false)
      add(:delta, :integer, null: false)
      add(:consumed, :boolean, null: false, default: false)
    end

    create(unique_index(:a0_analysis_events, [:event_id]))
    create(index(:a0_analysis_events, [:target_id, :hour], where: "consumed=false"))

    create table(:a0_analysis_hours) do
      add(:target_id, :bigint, null: false)
      add(:hour, :bigint, null: false)
      add(:net, :bigint, null: false)
      add(:adds, :bigint, null: false)
      add(:removes, :bigint, null: false)
    end

    create(unique_index(:a0_analysis_hours, [:target_id, :hour]))

    create table(:a0_analysis_checkpoints) do
      add(:target_id, :bigint, null: false)
      add(:cutoff, :bigint, null: false)
      add(:total, :bigint, null: false)
      add(:generation, :bigint, null: false)
    end

    create(unique_index(:a0_analysis_checkpoints, [:target_id, :cutoff]))
  end
end

defmodule InteractionA0.AnalysisPendingIndexMigration do
  use Ecto.Migration

  def change do
    create(
      index(:a0_analysis_events, [:target_id, :id],
        name: :a0_analysis_events_target_id_id_pending_index,
        where: "consumed=false"
      )
    )
  end
end

defmodule InteractionA0.Analysis do
  @moduledoc """
  UTC 小时净变化与检查点的隔离实验，不接入产品统计。

      事件 -> 唯一入账 / 小时净值 -> 代次保护检查点 -> 完整度读取
  """
  import Ecto.Query
  alias InteractionA0.AnalysisRepo, as: Repo

  # 小时编号是 Unix UTC 秒数整除 3600，不带本地时区语义。
  def hour(datetime), do: div(DateTime.to_unix(datetime), 3600)

  def init(target, anchor_hour, total \\ 0) do
    Repo.insert_all(
      "a0_analysis_progress",
      [%{target_id: target, generation: 0, anchor_hour: anchor_hour, anchor_total: total}],
      on_conflict: :nothing
    )
  end

  def progress(target, lock \\ "FOR UPDATE") do
    query =
      from(p in "a0_analysis_progress",
        where: p.target_id == ^target,
        select: %{
          generation: p.generation,
          anchor_hour: p.anchor_hour,
          anchor_total: p.anchor_total,
          dirty_from: p.dirty_from,
          published_until: p.published_until,
          calculating_until: p.calculating_until
        }
      )

    locked =
      case lock do
        "FOR UPDATE" -> from(p in query, lock: "FOR UPDATE")
        "FOR SHARE" -> from(p in query, lock: "FOR SHARE")
      end

    Repo.one!(locked)
  end

  def append(target, hour, delta, id \\ Ecto.UUID.generate()) do
    Repo.transaction(fn ->
      p = progress(target)
      if hour < p.anchor_hour, do: Repo.rollback(:outside_coverage)

      {n, _} =
        Repo.insert_all(
          "a0_analysis_events",
          [
            %{
              event_id: Ecto.UUID.dump!(id),
              target_id: target,
              hour: hour,
              delta: delta,
              consumed: false
            }
          ],
          on_conflict: :nothing
        )

      if n == 0 do
        previous =
          Repo.one!(
            from(e in "a0_analysis_events",
              where: e.event_id == type(^id, Ecto.UUID),
              select: %{target: e.target_id, hour: e.hour, delta: e.delta}
            )
          )

        if previous != %{target: target, hour: hour, delta: delta},
          do: Repo.rollback(:event_conflict)
      end

      n
    end)
  end

  def consume(target, limit) do
    Repo.transaction(fn ->
      p = progress(target)

      events =
        Repo.all(
          from(e in "a0_analysis_events",
            where: e.target_id == ^target and e.consumed == false,
            order_by: e.id,
            limit: ^limit,
            select: %{id: e.id, hour: e.hour, delta: e.delta},
            lock: "FOR UPDATE"
          )
        )

      Enum.group_by(events, & &1.hour)
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.each(fn {h, group} ->
        row = %{
          target_id: target,
          hour: h,
          net: Enum.sum(Enum.map(group, & &1.delta)),
          adds: Enum.count(group, &(&1.delta > 0)),
          removes: Enum.count(group, &(&1.delta < 0))
        }

        Repo.insert_all("a0_analysis_hours", [row],
          conflict_target: [:target_id, :hour],
          on_conflict: [inc: [net: row.net, adds: row.adds, removes: row.removes]]
        )
      end)

      upper =
        Enum.reject([p.published_until, p.calculating_until], &is_nil/1)
        |> Enum.max(fn -> p.anchor_hour end)

      late = Enum.filter(events, &(&1.hour < upper))

      if late != [] do
        earliest = Enum.min(Enum.map(late, & &1.hour) ++ Enum.reject([p.dirty_from], &is_nil/1))

        # 分段修复可能不经过原来的日检查点；不能在清除 dirty 后让旧中间点重新可读。
        Repo.delete_all(
          from(c in "a0_analysis_checkpoints",
            where: c.target_id == ^target and c.cutoff > ^earliest
          )
        )

        Repo.update_all(from(p in "a0_analysis_progress", where: p.target_id == ^target),
          set: [dirty_from: earliest],
          inc: [generation: 1]
        )
      end

      ids = Enum.map(events, & &1.id)
      Repo.update_all(from(e in "a0_analysis_events", where: e.id in ^ids), set: [consumed: true])
      length(ids)
    end)
  end

  def begin_checkpoint(target, cutoff) do
    Repo.transaction(fn ->
      p = progress(target)

      base = checkpoint_base(target, cutoff, p)

      if cutoff <= p.anchor_hour or cutoff - base.hour > 168,
        do: Repo.rollback(:unbounded_segment)

      token = p.generation + 1

      Repo.update_all(from(p in "a0_analysis_progress", where: p.target_id == ^target),
        set: [generation: token, calculating_until: cutoff]
      )

      %{
        target: target,
        cutoff: cutoff,
        token: token,
        anchor_hour: base.hour,
        anchor_total: base.total
      }
    end)
  end

  def compute(claim) do
    net =
      Repo.one(
        from(h in subquery(hour_values(claim.target, claim.anchor_hour, claim.cutoff)),
          select: type(sum(h.net), :integer)
        )
      ) || 0

    Map.put(claim, :total, claim.anchor_total + net)
  end

  def publish(result) do
    Repo.transaction(fn ->
      p = progress(result.target)

      if p.generation != result.token or p.calculating_until != result.cutoff,
        do: Repo.rollback(:stale_generation)

      Repo.insert_all(
        "a0_analysis_checkpoints",
        [
          %{
            target_id: result.target,
            cutoff: result.cutoff,
            total: result.total,
            generation: result.token
          }
        ],
        conflict_target: [:target_id, :cutoff],
        on_conflict: {:replace, [:total, :generation]}
      )

      # 迟到影响所有后续累计点；修正早期点不能清除后续失效依据。
      upper = max(p.published_until || result.cutoff, result.cutoff)

      dirty =
        if result.cutoff >= upper,
          do: nil,
          else: max(p.dirty_from || result.cutoff, result.cutoff)

      Repo.update_all(from(p in "a0_analysis_progress", where: p.target_id == ^result.target),
        set: [published_until: upper, calculating_until: nil, dirty_from: dirty]
      )

      result.total
    end)
  end

  def checkpoint(target, cutoff) do
    with {:ok, claim} <- begin_checkpoint(target, cutoff), do: claim |> compute() |> publish()
  end

  def next_cutoff(target, cutoff) do
    Repo.transaction(fn ->
      p = progress(target, "FOR SHARE")
      base = checkpoint_base(target, cutoff, p)
      min(cutoff, base.hour + 168)
    end)
  end

  def pending(target) do
    Repo.aggregate(
      from(e in "a0_analysis_events", where: e.target_id == ^target and e.consumed == false),
      :count
    )
  end

  def pending?(target) do
    Repo.exists?(
      from(e in "a0_analysis_events", where: e.target_id == ^target and e.consumed == false)
    )
  end

  def recovery_status(target) do
    Repo.transaction(fn -> progress(target, "FOR SHARE") end)
  end

  defp checkpoint_base(target, cutoff, p) do
    safe = min(cutoff, p.dirty_from || cutoff)

    Repo.one(
      from(c in "a0_analysis_checkpoints",
        where: c.target_id == ^target and c.cutoff <= ^safe,
        order_by: [desc: c.cutoff],
        limit: 1,
        select: %{hour: c.cutoff, total: c.total}
      )
    ) || %{hour: p.anchor_hour, total: p.anchor_total}
  end

  def hour_values(target, first, last) do
    hot =
      from(h in "a0_analysis_hours",
        where: h.target_id == ^target and h.hour >= ^first and h.hour < ^last,
        select: %{hour: h.hour, net: h.net}
      )

    archived =
      from(h in "a0_analysis_archived_hours",
        where: h.target_id == ^target and h.hour >= ^first and h.hour < ^last,
        select: %{hour: h.hour, net: h.net}
      )

    union_all(hot, ^archived)
  end

  def archive(target, before_hour, limit \\ 1000) do
    Repo.transaction(fn ->
      p = progress(target)

      pending =
        Repo.exists?(
          from(e in "a0_analysis_events",
            where: e.target_id == ^target and e.hour < ^before_hour and e.consumed == false
          )
        )

      if pending or (p.dirty_from != nil and p.dirty_from < before_hour),
        do: Repo.rollback(:incomplete_range)

      rows =
        Repo.all(
          from(h in "a0_analysis_hours",
            where: h.target_id == ^target and h.hour < ^before_hour,
            order_by: h.hour,
            limit: ^limit,
            select: %{
              target_id: h.target_id,
              hour: h.hour,
              net: h.net,
              adds: h.adds,
              removes: h.removes
            },
            lock: "FOR UPDATE"
          )
        )

      Repo.insert_all("a0_analysis_archived_hours", rows,
        conflict_target: [:target_id, :hour],
        on_conflict:
          from(a in "a0_analysis_archived_hours",
            update: [
              set: [
                net: fragment("? + EXCLUDED.net", a.net),
                adds: fragment("? + EXCLUDED.adds", a.adds),
                removes: fragment("? + EXCLUDED.removes", a.removes)
              ]
            ]
          )
      )

      hours = Enum.map(rows, & &1.hour)

      Repo.delete_all(
        from(h in "a0_analysis_hours",
          where: h.target_id == ^target and h.hour in ^hours
        )
      )

      length(rows)
    end)
  end

  def read(target, cutoff) do
    Repo.transaction(fn ->
      p = progress(target, "FOR SHARE")

      pending =
        Repo.exists?(
          from(e in "a0_analysis_events",
            where: e.target_id == ^target and e.hour < ^cutoff and e.consumed == false
          )
        )

      cond do
        cutoff < p.anchor_hour ->
          %{status: :unknown, value: nil}

        pending or (p.dirty_from != nil and p.dirty_from < cutoff) ->
          %{status: :partial, value: nil}

        true ->
          point =
            Repo.one(
              from(c in "a0_analysis_checkpoints",
                where: c.target_id == ^target and c.cutoff <= ^cutoff,
                order_by: [desc: c.cutoff],
                limit: 1,
                select: %{hour: c.cutoff, total: c.total}
              )
            ) || %{hour: p.anchor_hour, total: p.anchor_total}

          net =
            Repo.one(
              from(h in subquery(hour_values(target, point.hour, cutoff)),
                select: type(sum(h.net), :integer)
              )
            ) || 0

          %{status: :complete, value: point.total + net}
      end
    end)
  end
end

defmodule InteractionA0.AnalysisArchiveMigration do
  use Ecto.Migration

  def change do
    create table(:a0_analysis_archived_hours) do
      add(:target_id, :bigint, null: false)
      add(:hour, :bigint, null: false)
      add(:net, :bigint, null: false)
      add(:adds, :bigint, null: false)
      add(:removes, :bigint, null: false)
    end

    create(unique_index(:a0_analysis_archived_hours, [:target_id, :hour]))
  end
end

defmodule InteractionA0.AnalysisRecovery do
  @moduledoc """
  隔离 Analysis 自动恢复器：有限批次入账，固定最长推迟，冲突后有界退避。

  游标来自数据库检查点；进程重启后重读进度，不依赖内存确认。
  """
  use GenServer
  alias InteractionA0.Analysis, as: A

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, Keyword.take(opts, [:name]))
  def metrics(pid), do: GenServer.call(pid, :metrics)

  @impl true
  def init(opts) do
    state = %{
      target: Keyword.fetch!(opts, :target),
      cutoff: Keyword.fetch!(opts, :cutoff),
      batch: Keyword.get(opts, :batch, 500),
      strategy: Keyword.get(opts, :strategy, :merged),
      poll_ms: Keyword.get(opts, :poll_ms, 10),
      max_defer_ms: Keyword.get(opts, :max_defer_ms, 500),
      base_backoff_ms: Keyword.get(opts, :base_backoff_ms, 20),
      max_backoff_ms: Keyword.get(opts, :max_backoff_ms, 200),
      oldest: nil,
      retry_at: nil,
      conflicts: 0,
      consumed: 0,
      calculations: 0,
      discarded: 0,
      intervals: [],
      samples: [],
      before_publish: Keyword.get(opts, :before_publish),
      attempts: []
    }

    send(self(), :tick)
    {:ok, state}
  end

  @impl true
  def handle_call(:metrics, _, state), do: {:reply, Map.drop(state, [:before_publish]), state}

  @impl true
  def handle_info(:tick, state) do
    now = System.monotonic_time(:millisecond)
    {:ok, n} = A.consume(state.target, state.batch)
    pending = A.pending?(state.target)
    {:ok, read} = A.read(state.target, state.cutoff)
    {:ok, progress} = A.recovery_status(state.target)
    needs = read.status != :complete or (progress.published_until || 0) < state.cutoff
    oldest = if needs, do: state.oldest || now, else: nil
    state = %{state | consumed: state.consumed + n, oldest: oldest}

    due =
      state.strategy == :immediate or not pending or
        (oldest != nil and now - oldest >= state.max_defer_ms)

    state =
      if needs and due and (state.retry_at == nil or now >= state.retry_at) do
        {:ok, cutoff} = A.next_cutoff(state.target, state.cutoff)
        {:ok, claim} = A.begin_checkpoint(state.target, cutoff)
        started_at = System.monotonic_time(:millisecond)
        computed = A.compute(claim)
        if hook = state.before_publish, do: hook.(computed)
        result = A.publish(computed)
        finished_at = System.monotonic_time(:millisecond)

        attempt = %{
          started_at_ms: started_at,
          finished_at_ms: finished_at,
          result: if(match?({:ok, _}, result), do: :published, else: :stale_generation)
        }

        state = %{state | calculations: state.calculations + 1}

        case result do
          {:ok, _} ->
            %{
              state
              | conflicts: 0,
                retry_at: nil,
                oldest: nil,
                intervals: [%{first: claim.anchor_hour, last: cutoff} | state.intervals],
                attempts: Enum.take([attempt | state.attempts], 1000)
            }

          {:error, :stale_generation} ->
            conflicts = min(state.conflicts + 1, 16)

            delay =
              min(state.max_backoff_ms, state.base_backoff_ms * Integer.pow(2, conflicts - 1))

            attempt = Map.put(attempt, :backoff_ms, delay)

            %{
              state
              | conflicts: conflicts,
                discarded: state.discarded + 1,
                retry_at: finished_at + delay,
                attempts: Enum.take([attempt | state.attempts], 1000)
            }
        end
      else
        state
      end

    sample = %{elapsed_ms: now, has_pending: pending, consumed: n}
    state = %{state | samples: Enum.take([sample | state.samples], 1000)}
    Process.send_after(self(), :tick, state.poll_ms)
    {:noreply, state}
  end
end
