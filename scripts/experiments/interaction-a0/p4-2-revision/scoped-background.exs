defmodule InteractionA0.P42R.ScopedBackground do
  @moduledoc "隔离本轮目标，原 G4 的领域确认路径保持不变。"
  import Ecto.Query
  alias InteractionA0.BackgroundRepo, as: Repo
  alias InteractionA0.ConsumerProgress, as: F

  def queues(scope),
    do: Enum.map(["dispatch", "stats", "preview"], &String.to_atom("p42r_" <> scope <> "_" <> &1))

  def role_queue(scope, role), do: String.to_atom("p42r_" <> scope <> "_" <> role)

  def dispatch(ids, limit \\ 500) do
    Repo.transaction(fn ->
      query =
        from(e in "a0_boundary_events",
          where: e.experiment_group == "g4" and e.dispatched == false and e.article_id in ^ids
        )

      events =
        Repo.all(
          from(e in query,
            order_by: e.id,
            limit: ^limit,
            select: %{id: e.id, article: e.article_id},
            lock: "FOR UPDATE SKIP LOCKED"
          )
        )

      Repo.insert_all(
        "a0_boundary_todos",
        Enum.map(events, &%{event_id: &1.id, article_id: &1.article, done: false}),
        on_conflict: :nothing
      )

      events
      |> Enum.map(& &1.article)
      |> Enum.uniq()
      |> Enum.sort()
      |> Enum.each(fn article ->
        time = DateTime.utc_now()

        Repo.insert_all(
          "a0_boundary_previews",
          [
            %{
              article_id: article,
              requested: 1,
              applied: 0,
              revision: 0,
              members: [],
              oldest_at: time
            }
          ],
          conflict_target: [:article_id],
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
      end)

      ids = Enum.map(events, & &1.id)

      Repo.update_all(from(e in "a0_boundary_events", where: e.id in ^ids),
        set: [dispatched: true]
      )

      length(ids)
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

defmodule InteractionA0.P42R.Worker do
  use Oban.Worker,
    queue: :p42r_scoped_stats,
    max_attempts: 3,
    unique: [
      period: 60,
      fields: [:worker, :args],
      states: [:available, :scheduled, :executing, :retryable]
    ]

  alias InteractionA0.P42R.ScopedBackground, as: Scoped
  alias InteractionA0.Background, as: B
  alias InteractionA0.ConsumerProgress, as: F
  @impl true
  def perform(%Oban.Job{args: %{"articles" => articles, "role" => role}}) do
    ids = Enum.map(articles, &Ecto.UUID.dump!/1)

    case role do
      "dispatch" ->
        Scoped.dispatch(ids)

      "stats" ->
        for target <- Scoped.stats_targets(ids),
            do: F.run("stats", target, fn -> B.publish(:g4, target) end)

      "preview" ->
        for target <- Scoped.preview_targets(ids),
            do: F.run("preview", target, fn -> B.preview(target) end)
    end

    :ok
  end
end

defmodule InteractionA0.P42R.BackgroundScanner do
  use GenServer
  alias InteractionA0.P42R.ScopedBackground, as: Scoped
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
        InteractionA0.P42R.Worker.new(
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
