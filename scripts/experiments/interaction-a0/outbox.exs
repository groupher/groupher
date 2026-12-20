defmodule InteractionA0.QueueRepo do
  use Ecto.Repo, otp_app: :groupher_server, adapter: Ecto.Adapters.Postgres
end

defmodule InteractionA0.OutboxMigration do
  use Ecto.Migration

  def change do
    create table(:a0_todos) do
      add(:run_id, :bigint, null: false)
      add(:consumer, :text, null: false)
      add(:target_id, :bigint, null: false)
      add(:done, :boolean, null: false, default: false)
      add(:inserted_at, :timestamptz, null: false)
    end

    create(index(:a0_todos, [:run_id, :consumer, :target_id, :id], where: "done = false"))

    create table(:a0_ready) do
      add(:run_id, :bigint, null: false)
      add(:consumer, :text, null: false)
      add(:target_id, :bigint, null: false)
      add(:requested, :bigint, null: false, default: 1)
      add(:applied, :bigint, null: false, default: 0)
      add(:generation, :bigint, null: false, default: 0)
      add(:claimed, :bigint, null: false, default: 0)
      add(:lease_until, :timestamptz)
      add(:oldest_at, :timestamptz, null: false)
      add(:available_at, :timestamptz, null: false)
      add(:failed, :boolean, null: false, default: false)
    end

    create(unique_index(:a0_ready, [:run_id, :consumer, :target_id]))

    create(
      index(:a0_ready, [:run_id, :consumer, :available_at, :oldest_at, :id],
        where: "requested > applied AND failed = false"
      )
    )

    create table(:a0_effects) do
      add(:ready_id, references(:a0_ready), null: false)
      add(:generation, :bigint, null: false)
      add(:covered, :bigint, null: false)
    end

    create(unique_index(:a0_effects, [:ready_id, :generation]))
  end
end

defmodule InteractionA0.Outbox do
  @moduledoc """
  隔离公共调度协议原型，模拟消费者只提交本地效果。

      待办 -> 数量或时间唤醒 -> 真实 Oban -> 代次校验 -> 原子确认
  """
  import Ecto.Query
  alias InteractionA0.QueueRepo, as: Repo

  def now, do: DateTime.utc_now()

  def request(run, consumer, target) do
    time = now()

    Repo.insert_all(
      "a0_ready",
      [
        %{
          run_id: run,
          consumer: consumer,
          target_id: target,
          requested: 1,
          applied: 0,
          generation: 0,
          claimed: 0,
          oldest_at: time,
          available_at: time,
          failed: false
        }
      ],
      conflict_target: [:run_id, :consumer, :target_id],
      on_conflict:
        from(r in "a0_ready",
          update: [
            inc: [requested: 1],
            set: [
              oldest_at:
                fragment(
                  "CASE WHEN ? = ? THEN ? ELSE ? END",
                  r.requested,
                  r.applied,
                  ^time,
                  r.oldest_at
                )
            ]
          ]
        )
    )
  end

  def claim(run, consumer, lease_seconds \\ 10) do
    time = now()

    Repo.transaction(fn ->
      row =
        Repo.one(
          from(r in "a0_ready",
            where:
              r.run_id == ^run and r.consumer == ^consumer and r.requested > r.applied and
                r.failed == false and r.available_at <= ^time and
                (is_nil(r.lease_until) or r.lease_until <= ^time),
            order_by: [asc: r.oldest_at, asc: r.id],
            limit: 1,
            select: %{id: r.id, requested: r.requested, generation: r.generation},
            lock: "FOR UPDATE SKIP LOCKED"
          )
        )

      if row do
        token = row.generation + 1

        Repo.update_all(from(r in "a0_ready", where: r.id == ^row.id),
          set: [
            generation: token,
            claimed: row.requested,
            lease_until: DateTime.add(time, lease_seconds)
          ]
        )

        %{id: row.id, token: token, covered: row.requested}
      end
    end)
  end

  def confirm(claim, opts \\ []) do
    Repo.transaction(fn ->
      time = now()

      row =
        Repo.one!(
          from(r in "a0_ready",
            where: r.id == ^claim.id,
            select: %{generation: r.generation, lease_until: r.lease_until, failed: r.failed},
            lock: "FOR UPDATE"
          )
        )

      if row.generation != claim.token or row.failed or
           DateTime.compare(row.lease_until, time) != :gt do
        Repo.rollback(:stale)
      end

      Repo.insert_all("a0_effects", [
        %{ready_id: claim.id, generation: claim.token, covered: claim.covered}
      ])

      Repo.update_all(from(r in "a0_ready", where: r.id == ^claim.id),
        set: [applied: claim.covered, lease_until: nil]
      )

      if opts[:rollback], do: Repo.rollback(:injected_failure)
      claim.covered
    end)
  end

  def fail(claim) do
    Repo.update_all(
      from(r in "a0_ready", where: r.id == ^claim.id and r.generation == ^claim.token),
      set: [failed: true, lease_until: nil]
    )
  end

  def retry(id) do
    Repo.update_all(from(r in "a0_ready", where: r.id == ^id),
      set: [failed: false, lease_until: nil, available_at: now()],
      inc: [generation: 1]
    )
  end

  def pending(run) do
    Repo.aggregate(
      from(r in "a0_ready", where: r.run_id == ^run and r.requested > r.applied),
      :count
    )
  end

  def dispatch(run, consumer, batch_threshold, max_age_seconds) do
    cutoff = DateTime.add(now(), -max_age_seconds)

    n =
      Repo.aggregate(
        from(r in "a0_ready",
          where:
            r.run_id == ^run and r.consumer == ^consumer and r.requested > r.applied and
              r.failed == false and r.available_at <= ^now()
        ),
        :count
      )

    aged =
      Repo.exists?(
        from(r in "a0_ready",
          where:
            r.run_id == ^run and r.consumer == ^consumer and r.requested > r.applied and
              r.failed == false and r.oldest_at <= ^cutoff
        )
      )

    if n > 0 and (n >= batch_threshold or aged) do
      %{run: run, consumer: consumer}
      |> InteractionA0.OutboxWorker.new()
      |> then(&Oban.insert(:interaction_a0_oban, &1))
    else
      {:ok, :idle}
    end
  end

  def dispatch_ms(run, consumer, threshold, max_age_ms) do
    time = now()

    eligible =
      from(r in "a0_ready",
        where:
          r.run_id == ^run and r.consumer == ^consumer and r.requested > r.applied and
            r.failed == false and r.available_at <= ^time and
            (is_nil(r.lease_until) or r.lease_until <= ^time)
      )

    n = Repo.aggregate(eligible, :count)
    oldest = Repo.one(from(r in eligible, select: min(r.oldest_at)))

    if n > 0 and (n >= threshold or DateTime.diff(time, oldest, :millisecond) >= max_age_ms) do
      %{run: run, consumer: consumer}
      |> InteractionA0.OutboxWorker.new()
      |> then(&Oban.insert(:interaction_a0_oban, &1))
    else
      {:ok, :idle}
    end
  end

  def direct_query(run, consumer, cursor) do
    from(t in "a0_todos",
      where:
        t.run_id == ^run and t.consumer == ^consumer and t.done == false and t.target_id > ^cursor,
      order_by: [asc: t.target_id, asc: t.id],
      limit: 1,
      select: t.target_id
    )
  end

  def ready_query(run, consumer) do
    from(r in "a0_ready",
      where:
        r.run_id == ^run and r.consumer == ^consumer and r.failed == false and
          r.requested > r.applied,
      order_by: [asc: r.available_at, asc: r.oldest_at, asc: r.id],
      limit: 1,
      select: r.target_id
    )
  end
end

defmodule InteractionA0.OutboxWorker do
  use Oban.Worker,
    queue: :a0_protocol,
    max_attempts: 3,
    unique: [
      period: 60,
      fields: [:worker, :args],
      states: [:available, :scheduled, :executing, :retryable]
    ]

  @impl true
  def perform(%Oban.Job{args: %{"run" => run, "consumer" => consumer}}) do
    # 每轮有界，真实领域发布尚未接入。
    for _ <- 1..25 do
      case InteractionA0.Outbox.claim(run, consumer) do
        {:ok, nil} -> :idle
        {:ok, claim} -> InteractionA0.Outbox.confirm(claim)
        {:error, reason} -> raise inspect(reason)
      end
    end

    :ok
  end
end

defmodule InteractionA0.OutboxScanner do
  @moduledoc """
  隔离原型的定时补扫，进程重启后依赖数据库最早时间，不重置等待窗口。

      定时扫描 -> 数量/时间判断 -> 真实 Oban 唤醒 -> 领域确认
  """
  use GenServer
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)
  @impl true
  def init(opts) do
    send(self(), :tick)
    {:ok, opts}
  end

  @impl true
  def handle_info(:tick, opts) do
    InteractionA0.Outbox.dispatch_ms(
      Keyword.fetch!(opts, :run),
      Keyword.fetch!(opts, :consumer),
      Keyword.get(opts, :threshold, 500),
      Keyword.get(opts, :max_age_ms, 200)
    )

    Process.send_after(self(), :tick, Keyword.get(opts, :poll_ms, 25))
    {:noreply, opts}
  end
end
