Code.require_file("../../../../../scripts/experiments/interaction-a0/boundary.exs", __DIR__)
Code.require_file("../../../../../scripts/experiments/interaction-a0/runtime.exs", __DIR__)
Code.require_file("../../../../../scripts/experiments/interaction-a0/analysis.exs", __DIR__)

Code.require_file(
  "../../../../../scripts/experiments/interaction-a0/analysis-source.exs",
  __DIR__
)

defmodule InteractionA0.AnalysisSourceTest do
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
  @endpoint InteractionA0.Endpoint
  @moduletag :performance
  @moduletag skip:
               System.get_env("TEST_REF_ISOLATED") != "1" or
                 System.get_env("A0_ANALYSIS_SOURCE") != "1"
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

  test "real add and remove remain incomplete before handoff, roll back atomically then retain both actions" do
    {article, path, [actor | _]} = fixture()
    target = System.system_time(:microsecond)
    hour = A.hour(DateTime.utc_now())
    A.init(target, hour)
    assert {:ok, 0} = A.checkpoint(target, hour + 1)
    request(path, actor, "UpvotePost")
    request(path, actor, "UndoUpvotePost")
    assert {:ok, %{status: :complete, value: 0}} = A.read(target, hour + 1)

    assert {:ok, %{status: :partial, value: nil, source_pending: 2}} =
             S.read(article, target, hour + 1)

    assert {:error, :handoff_rollback} =
             S.dispatch(article, target, 500,
               before_commit: fn -> AR.rollback(:handoff_rollback) end
             )

    assert S.pending(article, target) == 2 and A.pending(target) == 0
    assert {:ok, 2} = S.dispatch(article, target)
    assert {:ok, 0} = S.dispatch(article, target)

    assert {:ok, %{status: :partial, value: nil, source_pending: 0}} =
             S.read(article, target, hour + 1)

    assert {:ok, 2} = A.consume(target, 500)
    assert {:ok, 0} = A.checkpoint(target, hour + 1)

    assert {:ok, %{status: :complete, value: 0, source_pending: 0}} =
             S.read(article, target, hour + 1)

    totals =
      AR.one!(
        from(h in "a0_analysis_hours",
          where: h.target_id == ^target and h.hour == ^hour,
          select: %{net: h.net, adds: h.adds, removes: h.removes}
        )
      )

    assert totals == %{net: 0, adds: 1, removes: 1}
    assert {:ok, 2} = B.dispatch(500, article)
    assert {:ok, 2} = F.run("stats", article, fn -> B.publish(:g4, article) end)
    assert {:ok, _} = F.run("preview", article, fn -> B.preview(article) end)
    assert snapshot(article).count == 0

    preview =
      Repo.one!(
        from(p in "a0_boundary_previews",
          where: p.article_id == type(^article, Ecto.UUID),
          select: %{requested: p.requested, applied: p.applied, members: p.members}
        )
      )

    assert preview.requested == preview.applied and preview.members == []

    record("add-remove", %{
      analysis: totals,
      stats: snapshot(article),
      preview: preview,
      source_events: 2,
      note: "Achievement/Notification 不在 G4，本测试不声称这些效果已交付"
    })
  end

  test "same event identity with conflicting imported content cannot become a false source acknowledgement" do
    {article, path, [actor | _]} = fixture()
    target = System.system_time(:microsecond)
    hour = A.hour(DateTime.utc_now())
    A.init(target, hour)
    request(path, actor, "UpvotePost")

    source =
      AR.one!(
        from(e in "a0_boundary_events",
          where: e.article_id == type(^article, Ecto.UUID),
          select: %{
            id: type(e.event_id, Ecto.UUID),
            occurred_at: type(e.occurred_at, :utc_datetime)
          }
        )
      )

    assert {:ok, 1} = A.append(target, A.hour(source.occurred_at), -1, source.id)
    assert {:ok, 1} = A.consume(target, 500)
    assert {:ok, -1} = A.checkpoint(target, hour + 1)
    assert {:ok, %{status: :complete, value: -1}} = A.read(target, hour + 1)
    assert S.pending(article, target) == 1
    assert {:error, :event_conflict} = S.dispatch(article, target)

    assert {:ok, %{status: :partial, value: nil, source_pending: 1}} =
             S.read(article, target, hour + 1)

    settle_g4(article)

    record("content-conflict", %{
      source_pending: 1,
      conflict: "event_conflict",
      public_value: nil,
      note: "直接污染 Analysis 入账内容为故障注入；正常源载荷没有被更改"
    })
  end

  test "today's unhanded real source does not make an unrelated historical cutoff partial" do
    {article, path, [actor | _]} = fixture()
    target = System.system_time(:microsecond)
    hour = A.hour(DateTime.utc_now())
    A.init(target, hour - 48)
    assert {:ok, 0} = A.checkpoint(target, hour - 24)
    request(path, actor, "UpvotePost")
    assert S.pending(article, target) == 1

    assert {:ok, %{status: :complete, value: 0, source_pending: 0}} =
             S.read(article, target, hour - 24)

    assert {:ok, %{status: :partial, value: nil, source_pending: 1}} =
             S.read(article, target, hour + 1)

    assert {:ok, 1} = S.dispatch(article, target)

    assert {:ok, %{status: :partial, value: nil, source_pending: 0}} =
             S.read(article, target, hour + 1)

    assert {:ok, %{status: :complete, value: 0, source_pending: 0}} =
             S.read(article, target, hour - 24)

    settle_g4(article)

    record("cutoff-scope", %{
      pending_today: 1,
      yesterday_complete: true,
      today_before_handoff: "partial",
      today_after_handoff_before_aggregation: "partial"
    })
  end

  test "continuous real Fact toggles overlap full rebuild and converge after input stops" do
    {article, path, actors} = fixture()
    parent = self()

    maintenance =
      Task.async(fn ->
        for round <- 1..6 do
          started = System.monotonic_time(:microsecond)

          assert {:ok, _} =
                   B.publish(:g4, article, 500,
                     rebuild: true,
                     locked: fn ->
                       send(parent, {:repair_round, self(), round})

                       receive do
                         {:release, ^round} -> :ok
                       after
                         10_000 -> raise "repair barrier expired"
                       end
                     end
                   )

          saved = snapshot(article)
          expected = if rem(round, 2) == 1, do: 3, else: 0
          assert saved.count == expected and saved.cardinality == expected

          %{
            round: round,
            started_us: started,
            finished_us: System.monotonic_time(:microsecond),
            snapshot: saved
          }
        end
      end)

    writes =
      for round <- 1..6 do
        assert_receive {:repair_round, repair, ^round}, 5000
        operation = if rem(round, 2) == 1, do: "UpvotePost", else: "UndoUpvotePost"

        results =
          actors
          |> Task.async_stream(
            fn actor ->
              started = System.monotonic_time(:microsecond)
              request(path, actor, operation)
              %{started_us: started, committed_response_us: System.monotonic_time(:microsecond)}
            end,
            max_concurrency: 3,
            timeout: 10_000
          )
          |> Enum.map(fn {:ok, value} -> value end)

        send(repair, {:release, round})
        %{round: round, requests: results}
      end

    repairs = Task.await(maintenance, 10_000)

    # 每轮的三个真实命令均在该轮修复持凭证锁期间提交，不依赖 sleep 猜测重叠。
    for {repair, write} <- Enum.zip(repairs, writes), request <- write.requests do
      assert request.started_us >= repair.started_us
      assert request.committed_response_us <= repair.finished_us
    end

    assert {:ok, 18} = B.dispatch(500, article)
    assert {:ok, 18} = F.run("stats", article, fn -> B.publish(:g4, article) end)
    assert {:ok, _} = F.run("preview", article, fn -> B.preview(article) end)
    expected = Repo.aggregate(from(f in ArticleUpvote, where: f.article_id == ^article), :count)
    assert expected == 0
    assert %{count: 0, cardinality: 0} = snapshot(article)

    record("continuous-repair", %{
      effective_events: 18,
      rebuilds: 6,
      repairs: repairs,
      writes: writes,
      final_facts: expected,
      final_stats: snapshot(article)
    })
  end

  defp settle_g4(article) do
    assert {:ok, _} = B.dispatch(500, article)
    assert {:ok, _} = F.run("stats", article, fn -> B.publish(:g4, article) end)
    assert {:ok, _} = F.run("preview", article, fn -> B.preview(article) end)
  end

  defp snapshot(article) do
    Bg.one!(
      from(s in "a0_boundary_stats",
        where: s.article_id == type(^article, Ecto.UUID),
        select: %{
          count: s.count,
          cardinality: fragment("rb64_cardinality(?)", s.user_ids),
          revision: s.revision
        }
      )
    )
  end

  defp record(suffix, value) do
    File.write!(
      System.fetch_env!("A0_ANALYSIS_SOURCE_REPORT") <> "." <> suffix <> ".json",
      Jason.encode!(value) <> "\n"
    )
  end

  defp fixture do
    users =
      for _ <- 1..4 do
        key = Ecto.UUID.generate() |> String.replace("-", "")

        {:ok, u} =
          db_insert(
            :user,
            mock_attrs(:user, %{
              login: "as" <> String.slice(key, 0, 16),
              email: key <> "@example.test"
            })
          )

        u
      end

    [owner | actors] = users
    {:ok, community} = mock_community(owner)
    {_, article, _, _} = mock_article(:post, community, owner)
    binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)

    {article.id,
     %{community: community.slug, thread: "POST", innerId: to_string(binding.inner_id)}, actors}
  end

  defp request(path, actor, operation) do
    doc =
      File.read!(Path.join(System.fetch_env!("SCENARIO_GRAPHQL_DIR"), operation <> ".graphql"))

    field = if operation == "UpvotePost", do: "upvotePost", else: "undoUpvotePost"

    response =
      simu_conn(:user, actor)
      |> put_private(:a0_group, :g4)
      |> post("/graphql", %{
        query: doc,
        operationName: operation,
        variables: %{article: path, commandId: Ecto.UUID.generate()}
      })
      |> json_response(200)

    assert response["errors"] in [nil, []], inspect(response)
    assert response["data"][field]["reactionOutcome"] == "CHANGED"
  end
end
