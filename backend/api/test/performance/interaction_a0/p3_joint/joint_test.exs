Code.require_file("../../../../../../scripts/experiments/interaction-a0/boundary.exs", __DIR__)
Code.require_file("../../../../../../scripts/experiments/interaction-a0/runtime.exs", __DIR__)
Code.require_file("../../../../../../scripts/experiments/interaction-a0/analysis.exs", __DIR__)

Code.require_file(
  "../../../../../../scripts/experiments/interaction-a0/analysis-source.exs",
  __DIR__
)

Code.require_file(
  "../../../../../../scripts/experiments/interaction-a0/core-architecture/paths.exs",
  __DIR__
)

defmodule InteractionA0.P3JointTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  import Phoenix.ConnTest
  import Plug.Conn
  import GroupherServer.Support.Factory
  import GroupherServer.Test.ConnSimulator
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{ArticleBinding, ArticleUpvote}
  alias InteractionA0.AnalysisRepo, as: AR
  alias InteractionA0.BackgroundRepo, as: Bg
  alias InteractionA0.Background, as: B
  alias InteractionA0.ConsumerProgress, as: F
  alias InteractionA0.Analysis, as: A
  alias InteractionA0.AnalysisSource, as: S
  @endpoint InteractionA0.Diagnostics.Endpoint
  @moduletag :performance
  @moduletag skip:
               System.get_env("TEST_REF_ISOLATED") != "1" or
                 System.get_env("A0_P3_JOINT") != "1"
  @moduletag timeout: 120_000

  setup_all do
    target = Application.fetch_env!(:groupher_server, :managed_database_target)
    assert target[:database] == "groupher_groupher_d6af7f10_d6af7f107ce11860_test"
    {:ok, runtime} = InteractionA0.Runtime.prepare()
    on_exit(fn -> InteractionA0.Runtime.restore(runtime) end)

    start_supervised!(
      {AR, Keyword.merge(Repo.config(), pool: DBConnection.ConnectionPool, pool_size: 2)}
    )

    Ecto.Migrator.up(AR, 20_991_218_000_003, InteractionA0.AnalysisMigration, log: false)
    Ecto.Migrator.up(AR, 20_991_218_000_006, InteractionA0.AnalysisArchiveMigration, log: false)

    Ecto.Migrator.up(AR, 20_991_219_000_008, InteractionA0.AnalysisPendingIndexMigration,
      log: false
    )

    :ok
  end

  test "net zero retains four historical actions" do
    f = fixture()
    [actor | _] = f.actors
    commands = for op <- [:add, :remove, :add, :remove], do: request(f, actor, op)
    verify(f, commands, [], "net-zero")
  end

  test "interleaved members, replay and no-op" do
    f = fixture()
    [a, b, c] = f.actors
    first = request(f, a, :add)
    commands = [first, request(f, b, :add), request(f, a, :remove), request(f, c, :add)]
    replay = request(f, a, :add, first.command, "CHANGED", false)
    noop = request(f, b, :add, Ecto.UUID.generate(), "UNCHANGED", true)
    assert replay.ref == first.ref
    verify(f, commands, [c.id, b.id], "interleaved", [replay, noop])
  end

  test "Analysis rollback does not block Stats and Preview; explicit recovery without input" do
    f = fixture()
    [a, b | _] = f.actors
    commands = [request(f, a, :add), request(f, b, :add), request(f, a, :remove)]
    events = source(f.article)
    cutoff = cutoff(events)

    assert {:error, :handoff_rollback} =
             S.dispatch(f.article, f.target, 500,
               before_commit: fn -> AR.rollback(:handoff_rollback) end
             )

    assert S.pending(f.article, f.target) == 3 and A.pending(f.target) == 0

    assert {:ok, %{status: :partial, value: nil, source_pending: 3}} =
             S.read(f.article, f.target, cutoff)

    assert ledger(f.target) == []
    settle(f.article, 3)
    pre = projection(f.article, [b.id])
    assert S.pending(f.article, f.target) == 3

    record("isolated-recovery-before", %{
      error: "handoff_rollback",
      source_pending: 3,
      analysis_pending: 0,
      analysis_ledger: ledger(f.target),
      projection: pre,
      events: source(f.article),
      recovery_trigger: "manual independent source scan"
    })

    verify(f, commands, [b.id], "isolated-recovery", [], pre)
  end

  defp verify(f, commands, members, name, additional \\ [], recovered_projection \\ nil) do
    events = source(f.article)
    assert length(events) == length(commands)
    assert MapSet.new(events, & &1.ref) == MapSet.new(commands, & &1.ref)

    assert Enum.map(events, &{&1.ref, &1.actor, &1.action}) ==
             Enum.map(commands, &{&1.ref, &1.actor, &1.action})

    assert length(Enum.uniq_by(events, & &1.id)) == length(events)

    if recovered_projection == nil, do: settle(f.article, length(events))
    before = projection(f.article, members)
    if recovered_projection, do: assert(before == recovered_projection)

    assert {:ok, n} = S.dispatch(f.article, f.target)
    assert n == length(events)
    assert {:ok, 0} = S.dispatch(f.article, f.target)
    assert {:ok, ^n} = A.consume(f.target, 500)
    assert {:ok, 0} = A.consume(f.target, 500)

    expected =
      Enum.map(events, fn e ->
        %{
          id: e.id,
          hour: A.hour(e.at),
          delta: if(e.action == "add", do: 1, else: -1),
          consumed: true
        }
      end)

    assert Enum.sort(ledger(f.target)) == Enum.sort(expected)

    totals =
      expected
      |> Enum.group_by(& &1.hour)
      |> Enum.map(fn {hour, es} ->
        adds = Enum.count(es, &(&1.delta == 1))
        removes = length(es) - adds
        %{hour: hour, adds: adds, removes: removes, net: adds - removes}
      end)

    actual =
      AR.all(
        from(h in "a0_analysis_hours",
          where: h.target_id == ^f.target,
          select: %{hour: h.hour, adds: h.adds, removes: h.removes, net: h.net}
        )
      )

    assert Enum.sort(actual) == Enum.sort(totals)
    assert {:ok, total} = A.checkpoint(f.target, cutoff(events))
    assert total == length(members)

    assert {:ok, %{status: :complete, value: ^total, source_pending: 0}} =
             S.read(f.article, f.target, cutoff(events))

    assert A.pending(f.target) == 0
    assert {:ok, 0} = B.dispatch(500, f.article)
    assert {:ok, 0} = F.run("stats", f.article, fn -> B.publish(:g4, f.article) end)
    assert {:ok, _} = F.run("preview", f.article, fn -> B.preview(f.article) end)
    assert projection(f.article, members) == before
    assert Enum.all?(source(f.article), & &1.dispatched)

    record(name, %{
      commands: commands,
      additional: additional,
      events: source(f.article),
      ledger: ledger(f.target),
      hours: actual,
      projection: before,
      analysis_source_pending: 0,
      analysis_pending: 0,
      duplicate_handoff: 0,
      recovered_after_rollback: recovered_projection != nil
    })
  end

  defp cutoff(events), do: Enum.max(Enum.map(events, &A.hour(&1.at))) + 1

  defp settle(article, n) do
    assert {:ok, ^n} = B.dispatch(500, article)
    assert {:ok, ^n} = F.run("stats", article, fn -> B.publish(:g4, article) end)
    assert {:ok, _} = F.run("preview", article, fn -> B.preview(article) end)
  end

  defp source(article) do
    Repo.all(
      from(e in "a0_boundary_events",
        where: e.article_id == type(^article, Ecto.UUID),
        order_by: e.id,
        select: %{
          id: type(e.event_id, Ecto.UUID),
          ref: type(e.operation_ref, Ecto.UUID),
          actor: e.actor_id,
          action: e.action,
          at: type(e.occurred_at, :utc_datetime),
          dispatched: e.dispatched
        }
      )
    )
  end

  defp ledger(target) do
    AR.all(
      from(e in "a0_analysis_events",
        where: e.target_id == ^target,
        select: %{
          id: type(e.event_id, Ecto.UUID),
          hour: e.hour,
          delta: e.delta,
          consumed: e.consumed
        }
      )
    )
  end

  defp projection(article, members) do
    fact = Repo.all(from(f in ArticleUpvote, where: f.article_id == ^article, select: f.user_id))
    assert Enum.sort(fact) == Enum.sort(members)

    stats =
      Bg.one!(
        from(s in "a0_boundary_stats",
          where: s.article_id == type(^article, Ecto.UUID),
          select: %{
            count: s.count,
            members: fragment("rb64_to_array(?)", s.user_ids),
            revision: s.revision
          }
        )
      )

    assert stats.count == length(members) and Enum.sort(stats.members) == Enum.sort(members)

    preview =
      Bg.one!(
        from(p in "a0_boundary_previews",
          where: p.article_id == type(^article, Ecto.UUID),
          select: %{
            members: p.members,
            requested: p.requested,
            applied: p.applied,
            revision: p.revision
          }
        )
      )

    assert Enum.map(preview.members, & &1["user_id"]) == members
    assert preview.requested == preview.applied

    pending =
      Bg.aggregate(
        from(t in "a0_boundary_todos",
          where: t.article_id == type(^article, Ecto.UUID) and not t.done
        ),
        :count
      )

    assert pending == 0

    %{
      stats: stats,
      preview: preview,
      pending: pending,
      stats_publications:
        Bg.aggregate(
          from(p in "a0_boundary_publication_events",
            where: p.article_id == type(^article, Ecto.UUID)
          ),
          :count
        ),
      preview_publications:
        Bg.aggregate(
          from(p in "a0_boundary_preview_publication_events",
            where: p.article_id == type(^article, Ecto.UUID)
          ),
          :count
        )
    }
  end

  defp request(
         f,
         actor,
         operation,
         id \\ Ecto.UUID.generate(),
         outcome \\ "CHANGED",
         active \\ nil
       ) do
    active = if is_nil(active), do: operation == :add, else: active
    name = if operation == :add, do: "UpvotePost", else: "UndoUpvotePost"
    field = if operation == :add, do: "upvotePost", else: "undoUpvotePost"

    body =
      simu_conn(:user, actor)
      |> put_private(:a0_group, :g4)
      |> put_private(:d12_variant, :fact_fused)
      |> post("/graphql", %{
        query:
          File.read!(Path.join(System.fetch_env!("SCENARIO_GRAPHQL_DIR"), name <> ".graphql")),
        operationName: name,
        variables: %{article: f.path, commandId: id}
      })
      |> json_response(200)

    assert body["errors"] in [nil, []], inspect(body["errors"])
    result = body["data"][field]
    assert result["commandId"] == id and result["reactionOutcome"] == outcome
    assert result["interactionState"]["viewerHasUpvoted"] == active

    assert Repo.exists?(
             from(v in ArticleUpvote,
               where: v.article_id == ^f.article and v.user_id == ^actor.id
             )
           ) == active

    receipt = Repo.one!(from(r in CMS.Model.CommandReceipt, where: r.command_id == ^id))
    assert receipt.confirmation["data"]["outcome"] == String.downcase(outcome)
    assert receipt.confirmation["data"]["target_id"] == f.article

    %{
      command: id,
      actor: actor.id,
      ref: receipt.operation_ref,
      action: Atom.to_string(operation),
      outcome: outcome,
      confirmation: receipt.confirmation,
      active: active
    }
  end

  defp fixture do
    users =
      for _ <- 1..4 do
        key = Ecto.UUID.generate() |> String.replace("-", "")

        {:ok, user} =
          db_insert(
            :user,
            mock_attrs(:user, %{
              login: "p3" <> String.slice(key, 0, 16),
              email: key <> "@example.test"
            })
          )

        user
      end

    [owner | actors] = users
    {:ok, community} = mock_community(owner)
    {_, article, _, _} = mock_article(:post, community, owner)
    binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)
    target = System.system_time(:microsecond)
    A.init(target, A.hour(DateTime.utc_now()))

    %{
      article: article.id,
      target: target,
      actors: actors,
      path: %{community: community.slug, thread: "POST", innerId: to_string(binding.inner_id)}
    }
  end

  defp record(name, data) do
    File.write!(
      Path.join(System.fetch_env!("A0_P3_REPORT"), name <> ".json"),
      Jason.encode!(data) <> "\n"
    )
  end
end
