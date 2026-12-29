defmodule InteractionA0.FairnessMigration do
  use Ecto.Migration

  def change do
    create(
      index(:a0_boundary_events, [:experiment_group, :article_id, :id],
        name: :a0_fair_dispatch_pending,
        where: "dispatched=false"
      )
    )

    create(
      index(:a0_boundary_previews, [:article_id],
        name: :a0_fair_preview_pending,
        where: "requested>applied"
      )
    )

    create table(:a0_fair_cursors) do
      add(:run_id, :uuid, null: false)
      add(:stage, :text, null: false)
      add(:article_id, :uuid)
    end

    create(unique_index(:a0_fair_cursors, [:run_id, :stage]))

    create table(:a0_fair_ready) do
      add(:run_id, :uuid, null: false)
      add(:stage, :text, null: false)
      add(:article_id, :uuid, null: false)
      add(:first_ready_at, :timestamptz, null: false)
      add(:served_at, :timestamptz, null: false)
    end

    create(unique_index(:a0_fair_ready, [:run_id, :stage, :article_id]))
    create(index(:a0_fair_ready, [:run_id, :stage, :served_at, :article_id]))

    create table(:a0_fair_services) do
      add(:run_id, :uuid, null: false)
      add(:stage, :text, null: false)
      add(:article_id, :uuid, null: false)
      add(:units, :integer, null: false)
      add(:started_at, :timestamptz, null: false)
      add(:finished_at, :timestamptz, null: false)
      add(:job_id, :bigint, null: false)
      add(:lane, :integer, null: false)
    end

    create(index(:a0_fair_services, [:run_id, :stage]))
  end
end

defmodule InteractionA0.Fairness do
  @moduledoc """
  隔离公平性候选：索引轮转，或补扫发现加独立就绪表。
  两者调用同一真实 Dispatcher、Stats 和 DTO Preview；每次最多服务一个目标。
  游标/就绪行只由后台更新，前台可靠事件事务不访问这些共享行。
  """
  import Ecto.Query
  alias InteractionA0.BackgroundRepo, as: Repo
  alias InteractionA0.Background, as: B

  def pending_query("dispatch", targets) do
    from(e in "a0_boundary_events",
      where:
        e.experiment_group == "g4" and e.dispatched == false and
          e.article_id in type(^targets, {:array, Ecto.UUID}),
      order_by: [e.article_id, e.id],
      select: e.article_id
    )
  end

  def pending_query("stats", targets) do
    from(t in "a0_boundary_todos",
      where: t.done == false and t.article_id in type(^targets, {:array, Ecto.UUID}),
      order_by: [t.article_id, t.id],
      select: t.article_id
    )
  end

  def pending_query("preview", targets) do
    from(p in "a0_boundary_previews",
      where: p.requested > p.applied and p.article_id in type(^targets, {:array, Ecto.UUID}),
      order_by: p.article_id,
      select: p.article_id
    )
  end

  def step(args, job_id) do
    %{
      "run" => run,
      "stage" => stage,
      "strategy" => strategy,
      "targets" => targets,
      "lane" => lane
    } = args

    Repo.transaction(fn ->
      selected =
        case strategy do
          "rotation" ->
            rotate(run, stage, targets)

          "ready" ->
            # 补扫发现不经前台目标共享行；每轮最多发现一个目标。
            if target = rotate(run, stage, targets) do
              now = DateTime.utc_now()

              Repo.insert_all(
                "a0_fair_ready",
                [
                  %{
                    run_id: Ecto.UUID.dump!(run),
                    stage: stage,
                    article_id: target,
                    first_ready_at: now,
                    served_at: now
                  }
                ],
                conflict_target: [:run_id, :stage, :article_id],
                on_conflict: :nothing
              )
            end

            Repo.one(
              from(r in "a0_fair_ready",
                where: r.run_id == type(^run, Ecto.UUID) and r.stage == ^stage,
                order_by: [r.served_at, r.article_id],
                limit: 1,
                select: r.article_id,
                lock: "FOR UPDATE SKIP LOCKED"
              )
            )
        end

      if selected do
        target = B.uuid(selected)
        started = DateTime.utc_now()

        units =
          case stage do
            "dispatch" ->
              {:ok, n} = B.dispatch(500, target)
              n

            "stats" ->
              {:ok, n} = B.publish(:g4, target, 500)
              n

            "preview" ->
              {:ok, generation} = B.preview(target)
              generation
          end

        finished = DateTime.utc_now()

        if strategy == "ready" do
          query =
            from(r in "a0_fair_ready",
              where:
                r.run_id == type(^run, Ecto.UUID) and
                  r.stage == ^stage and r.article_id == type(^target, Ecto.UUID)
            )

          if Repo.exists?(pending_query(stage, [target])) do
            Repo.update_all(query, set: [served_at: finished])
          else
            Repo.delete_all(query)
          end
        end

        Repo.insert_all("a0_fair_services", [
          %{
            run_id: Ecto.UUID.dump!(run),
            stage: stage,
            article_id: selected,
            units: units,
            started_at: started,
            finished_at: finished,
            job_id: job_id,
            lane: lane
          }
        ])

        units
      else
        0
      end
    end)
  end

  defp rotate(run, stage, targets) do
    Repo.insert_all("a0_fair_cursors", [%{run_id: Ecto.UUID.dump!(run), stage: stage}],
      on_conflict: :nothing
    )

    cursor =
      Repo.one!(
        from(c in "a0_fair_cursors",
          where: c.run_id == type(^run, Ecto.UUID) and c.stage == ^stage,
          select: %{article_id: c.article_id},
          lock: "FOR UPDATE"
        )
      )

    base = pending_query(stage, targets)

    after_cursor =
      if cursor.article_id,
        do: from(p in base, where: p.article_id > type(^B.uuid(cursor.article_id), Ecto.UUID)),
        else: base

    selected = Repo.one(from(p in after_cursor, limit: 1)) || Repo.one(from(p in base, limit: 1))

    if selected do
      Repo.update_all(
        from(c in "a0_fair_cursors",
          where: c.run_id == type(^run, Ecto.UUID) and c.stage == ^stage
        ),
        set: [article_id: selected]
      )
    end

    selected
  end
end

defmodule InteractionA0.FairnessWorker do
  use Oban.Worker,
    queue: :a0_fair_dispatch,
    max_attempts: 3,
    unique: [
      period: 60,
      fields: [:worker, :args],
      states: [:available, :scheduled, :executing, :retryable]
    ]

  @impl true
  def perform(%Oban.Job{id: id, args: args}) do
    {:ok, _} = InteractionA0.Fairness.step(args, id)
    :ok
  end
end

defmodule InteractionA0.FairnessScanner do
  use GenServer
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)
  @impl true
  def init(opts) do
    send(self(), :scan)
    {:ok, opts}
  end

  @impl true
  def handle_info(:scan, opts) do
    for stage <- ["dispatch", "stats", "preview"],
        lane <- if(stage == "preview", do: [0], else: [0, 1]) do
      queue =
        case stage do
          "dispatch" -> :a0_fair_dispatch
          "stats" -> :a0_fair_stats
          "preview" -> :a0_fair_preview
        end

      %{
        run: opts[:run],
        strategy: opts[:strategy],
        targets: opts[:targets],
        stage: stage,
        lane: lane
      }
      |> InteractionA0.FairnessWorker.new(queue: queue)
      |> then(&Oban.insert(:a0_fair_oban, &1))
      |> case do
        {:ok, _} -> :ok
        error -> raise inspect(error)
      end
    end

    Process.send_after(self(), :scan, 20)
    {:noreply, opts}
  end
end
