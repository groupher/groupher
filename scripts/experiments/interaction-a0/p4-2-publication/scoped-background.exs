defmodule InteractionA0.P42Publication.ScopedBackground do
  @moduledoc "隔离本轮目标，原 G4 的领域确认路径保持不变。"
  import Ecto.Query
  alias InteractionA0.BackgroundRepo, as: Repo
  alias InteractionA0.ConsumerProgress, as: F
  alias InteractionA0.P42Publication.Coverage

  def queues(scope),
    do:
      Enum.map(["dispatch", "stats", "preview"], &String.to_atom("p42pub_" <> scope <> "_" <> &1))

  def role_queue(scope, role), do: String.to_atom("p42pub_" <> scope <> "_" <> role)

  def dispatch(ids, limit \\ 500, opts \\ []) do
    Coverage.transaction(:dispatch, opts, fn ->
      Repo.transaction(fn ->
        events =
          Repo.all(
            from(e in "a0_boundary_events",
              where: e.experiment_group == "g4" and not e.dispatched and e.article_id in ^ids,
              order_by: e.id,
              limit: ^limit,
              select: %{id: e.id, article: e.article_id},
              lock: "FOR UPDATE SKIP LOCKED"
            )
          )

        Coverage.stage(:claimed)

        if events != [] do
          Repo.insert_all(
            "a0_boundary_todos",
            Enum.map(events, &%{event_id: &1.id, article_id: &1.article, done: false}),
            on_conflict: :nothing
          )

          time = DateTime.utc_now()
          targets = events |> Enum.map(& &1.article) |> Enum.uniq() |> Enum.sort()

          rows =
            Enum.map(targets, fn article ->
              %{
                article_id: article,
                requested: 1,
                applied: 0,
                revision: 0,
                members: [],
                oldest_at: time
              }
            end)

          {count, generations} =
            Repo.insert_all("a0_boundary_previews", rows,
              conflict_target: [:article_id],
              returning: [:article_id, :requested],
              on_conflict:
                from(p in "a0_boundary_previews",
                  update: [
                    inc: [requested: 1],
                    set: [
                      oldest_at:
                        fragment(
                          "CASE WHEN ? = ? THEN ? ELSE ? END",
                          p.requested,
                          p.applied,
                          ^time,
                          p.oldest_at
                        )
                    ]
                  ]
                )
            )

          true = count == length(targets)
          by_target = Map.new(generations, &{&1.article_id, &1.requested})
          ids = Enum.map(events, & &1.id)

          Repo.update_all(from(e in "a0_boundary_events", where: e.id in ^ids),
            set: [dispatched: true]
          )

          Coverage.note(%{
            events: Enum.map(events, &{&1.id, &1.article, Map.fetch!(by_target, &1.article)})
          })

          if callback = opts[:before_commit], do: callback.()
        end

        length(events)
      end)
    end)
  end

  def stats_targets(ids, limit \\ 25) do
    eligible =
      F.eligible(
        from(t in "a0_boundary_todos", where: t.article_id in ^ids and not t.done),
        "stats"
      )

    oldest =
      from(t in eligible,
        distinct: t.article_id,
        order_by: [t.article_id, t.id],
        select: %{article_id: t.article_id, oldest_id: t.id}
      )

    Repo.all(
      from(t in subquery(oldest),
        order_by: [t.oldest_id, t.article_id],
        limit: ^limit,
        select: type(t.article_id, Ecto.UUID)
      )
    )
  end

  def preview_targets(ids, limit \\ 25) do
    eligible =
      F.eligible(
        from(p in "a0_boundary_previews",
          where: p.article_id in ^ids and p.requested > p.applied
        ),
        "preview"
      )

    Repo.all(
      from(p in eligible,
        order_by: [p.oldest_at, p.article_id],
        limit: ^limit,
        select: type(p.article_id, Ecto.UUID)
      )
    )
  end

  def due?(ids, "dispatch") do
    sample =
      Repo.all(
        from(e in "a0_boundary_events",
          where: e.article_id in ^ids and not e.dispatched,
          order_by: e.id,
          limit: 500,
          select: e.occurred_at
        )
      )

    length(sample) == 500 or
      (sample != [] and
         DateTime.diff(DateTime.utc_now(), Enum.min(sample, DateTime), :millisecond) >= 200)
  end

  def due?(ids, "stats") do
    Repo.exists?(
      F.eligible(
        from(t in "a0_boundary_todos", where: t.article_id in ^ids and not t.done),
        "stats"
      )
    )
  end

  def due?(ids, "preview") do
    cutoff = DateTime.add(DateTime.utc_now(), -500, :millisecond)

    Repo.exists?(
      F.eligible(
        from(p in "a0_boundary_previews",
          where: p.article_id in ^ids and p.requested > p.applied and p.oldest_at <= ^cutoff
        ),
        "preview"
      )
    )
  end
end

defmodule InteractionA0.P42Publication.Worker do
  use Oban.Worker,
    queue: :p42pub_scoped_stats,
    max_attempts: 3,
    unique: [
      period: 60,
      fields: [:worker, :args],
      states: [:available, :scheduled, :executing, :retryable]
    ]

  alias InteractionA0.P42Publication.ScopedBackground, as: Scoped
  alias InteractionA0.P42Publication.Publisher, as: B
  alias InteractionA0.P42Publication.Coverage
  alias InteractionA0.ConsumerProgress, as: F
  @impl true
  def perform(%Oban.Job{
        id: job,
        args: %{"articles" => articles, "role" => role, "scope" => scope}
      }) do
    opts = [job: job, scope: scope, job_started: Coverage.now()]
    ids = Enum.map(articles, &Ecto.UUID.dump!/1)

    case role do
      "dispatch" ->
        Scoped.dispatch(ids, 500, opts)

      "stats" ->
        targets = Scoped.stats_targets(ids)
        opts = Keyword.put(opts, :targets_claimed, Coverage.now())

        for target <- targets,
            do:
              Coverage.transaction(:stats, opts, fn ->
                F.run("stats", target, fn -> B.publish(:g4, target) end)
              end)

      "preview" ->
        targets = Scoped.preview_targets(ids)
        opts = Keyword.put(opts, :targets_claimed, Coverage.now())

        for target <- targets,
            do:
              Coverage.transaction(:preview, opts, fn ->
                F.run("preview", target, fn -> B.preview(target) end)
              end)
    end

    :ok
  end
end

defmodule InteractionA0.P42Publication.BackgroundScanner do
  use GenServer
  alias InteractionA0.P42Publication.ScopedBackground, as: Scoped
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)
  @impl true
  def init(opts) do
    Process.send_after(self(), :scan, 50)
    {:ok, opts}
  end

  @impl true
  def handle_info(:scan, opts) do
    ids = Enum.map(opts[:articles], &Ecto.UUID.dump!/1)

    for role <- ["dispatch", "stats", "preview"] do
      allowed =
        role != "stats" or is_nil(opts[:hold_stats]) or :atomics.get(opts[:hold_stats], 1) == 0

      if allowed and Scoped.due?(ids, role) do
        InteractionA0.P42Publication.Worker.new(
          %{articles: opts[:articles], scope: opts[:scope], role: role},
          queue: Scoped.role_queue(opts[:scope], role)
        )
        |> then(&Oban.insert(:a0_boundary_oban, &1))
      end
    end

    Process.send_after(self(), :scan, 50)
    {:noreply, opts}
  end
end
