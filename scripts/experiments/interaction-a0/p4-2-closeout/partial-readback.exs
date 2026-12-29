# Post-failure read-only evidence from the owned database. Does not start any consumer.
import Ecto.Query
alias GroupherServer.Repo
alias GroupherServer.CMS.Model.{ArticleUpvote, CommandReceipt}

unless Mix.env() == :test and Repo.config()[:database] ==
         "groupher_groupher_d6af7f10_d6af7f107ce11860_test" and
       Application.fetch_env!(:groupher_server, :managed_database_target)[:database] ==
         Repo.config()[:database] do
  raise "requires the owned isolated test database"
end

directory = System.fetch_env!("A0_P42_PARTIAL")
baseline = directory |> Path.join("baseline.json") |> File.read!() |> Jason.decode!()
ids = Map.keys(baseline["mapping"])
raw_ids = Enum.map(ids, &Ecto.UUID.dump!/1)
targets = Map.values(baseline["mapping"])

Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
  observed = DateTime.utc_now()
  # The stream is a read-only query in its own transaction; no dispatcher or Analysis worker runs here.
  {:ok, count} = Repo.transaction(fn ->
    {:ok, file} = File.open(Path.join(directory, "partial-events.ndjson"), [:write, :binary, :raw, {:delayed_write, 65536, 100}])
    query = from(e in "a0_boundary_events",
      left_join: r in CommandReceipt, on: r.operation_ref == e.operation_ref,
      left_join: a in "a0_analysis_events", on: a.event_id == e.event_id,
      left_join: t in "a0_boundary_todos", on: t.event_id == e.id,
      where: e.article_id in ^raw_ids, order_by: e.id,
      select: %{event: type(e.event_id,Ecto.UUID), ref: type(e.operation_ref,Ecto.UUID),
        article: type(e.article_id,Ecto.UUID), actor: e.actor_id, action: e.action,
        at: type(e.occurred_at,:utc_datetime_usec), command: r.command_id, confirmation: r.confirmation,
        initiator: r.initiator_key, dispatched: e.dispatched, stats_done: t.done,
        target: a.target_id, hour: a.hour, delta: a.delta, consumed: a.consumed})
    try do
      Repo.stream(query, max_rows: 1000) |> Enum.reduce(0,fn row,n ->
        IO.binwrite(file,Jason.encode!(row)<>"\n")
        n+1
      end)
    after
      File.close(file)
    end
  end, timeout: 120_000)
  projections = for article <- ids do
    facts=Repo.all(from(f in ArticleUpvote,where: f.article_id==^article,
      select: f.user_id,order_by: f.user_id))
    stats=Repo.one(from(s in "a0_boundary_stats",where: s.article_id==type(^article,Ecto.UUID),
      select: %{revision: s.revision,count: s.count,cardinality: fragment("rb64_cardinality(?)",s.user_ids),members: fragment("rb64_to_array(?)",s.user_ids)}))
    preview=Repo.one(from(p in "a0_boundary_previews",where: p.article_id==type(^article,Ecto.UUID),
      select: %{revision: p.revision,requested: p.requested,applied: p.applied,members: p.members}))
    key=struct!(GroupherServer.CMS.Interactions.Model.MemberPreviewBatch,article_id: article,type: :upvote)
    {:ok, users}=GroupherServer.CMS.Interactions.MemberPreviews.Projection.members(key)
    %{article: article,facts: facts,stats: stats,preview: preview,
      expected_preview: Enum.map(users,& &1.user_id)}
  end
  hours=Repo.all(from(h in "a0_analysis_hours",where: h.target_id in ^targets,
    select: %{target: h.target_id,hour: h.hour,adds: h.adds,removes: h.removes,net: h.net}))
  progress=Repo.all(from(p in "a0_analysis_progress",where: p.target_id in ^targets,
    select: %{target: p.target_id,published_until: p.published_until,dirty_from: p.dirty_from,generation: p.generation}))
  jobs=Repo.all(from(j in Oban.Job,where: j.queue in ["a0_boundary_dispatch","a0_boundary_stats","a0_boundary_preview"],
    group_by: [j.queue,j.state],select: %{queue: j.queue,state: j.state,count: count(j.id),attempts: sum(j.attempt)}),
    prefix: "a0_boundary_jobs")
  File.write!(Path.join(directory,"partial-readback.json"),
    Jason.encode!(%{observed_at: observed,source_count: count,projections: projections,hours: hours,progress: progress,jobs: jobs})<>"\n")
end)
