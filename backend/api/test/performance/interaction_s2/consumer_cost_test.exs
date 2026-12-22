Code.require_file("../support/sql_case.exs", __DIR__)
Code.require_file("../support/s2_revision.exs", __DIR__)

defmodule GroupherServer.Performance.InteractionS2.ConsumerCostTest do
  @moduledoc "隔离事务内测量真实消费者批次的数据库成本。自动调度成本由 A8 runtime load 独立采集。"
  use GroupherServer.TestMate, async: false
  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Messaging, Performance, Repo}
  alias CMS.Interactions.{Consumers, MemberPreviews, Projection.AsyncStats}
  alias CMS.Interactions.Model.{ConsumerProgress, ConsumerTodo, InteractionEvent, ReactionStats}
  alias CMS.Outbox.InteractionDispatcher
  alias Performance.{S2Revision, SqlCapture, SqlCase}

  @moduletag :performance
  @moduletag skip: System.get_env("INTERACTION_S2_COST") != "1"
  @moduletag timeout: 300_000

  setup_all do
    if System.get_env("INTERACTION_S2_REVISION") do
      root = Path.expand("../../../../..", __DIR__)
      revision = S2Revision.load!(root)
      save(%{fixture: "revision", revision: revision})
    end

    :ok
  end

  setup do
    :ok = GroupherServer.Test.InteractionCacheFixture.configure!()
    :ok
  end

  test "真实 GraphQL 非作者有效变化、同命令重放及新命令无变化" do
    {community, article, _, author} = mock_article(:post)
    {:ok, actor} = db_insert(:user)
    conn = simu_conn(:user, actor)

    path = %{
      community: community.slug,
      thread: "POST",
      innerId: to_string(article_inner_id(article, community))
    }

    for {operation, field} <- [{"UpvotePost", "upvotePost"}, {"UndoUpvotePost", "undoUpvotePost"}] do
      variables = %{article: path, commandId: Ecto.UUID.generate()}
      source = from(e in InteractionEvent, where: e.article_ref == ^article.id)
      before = Repo.aggregate(source, :count)

      for {stage, request, expected} <- [
            {:changed, variables, "CHANGED"},
            {:replayed, variables, "CHANGED"},
            {:unchanged, %{variables | commandId: Ecto.UUID.generate()}, "UNCHANGED"}
          ] do
        {data, sample} = SqlCase.request(conn, operation, request)
        assert sample.status == "collected"
        assert data[field]["reactionOutcome"] == expected

        save(%{
          fixture: "graphql",
          phase: operation,
          stage: stage,
          sample: sample,
          metrics: SqlCapture.counts(sample.queries)
        })

        assert Repo.aggregate(source, :count) == before + 1
        consume_all("graphql/#{operation}/#{stage}")
      end
    end

    assert_delivery([article], actor, author, 1)
  end

  test "作者本人点赞没有通知，已有投影的再次点赞仍正常消费" do
    {community, article, _, actor} = mock_article(:post)
    conn = simu_conn(:user, actor)

    path = %{
      community: community.slug,
      thread: "POST",
      innerId: to_string(article_inner_id(article, community))
    }

    for {phase, operation, field} <- [
          {"first", "UpvotePost", "upvotePost"},
          {"withdraw", "UndoUpvotePost", "undoUpvotePost"},
          {"warm", "UpvotePost", "upvotePost"}
        ] do
      {data, sample} =
        SqlCase.request(conn, operation, %{article: path, commandId: Ecto.UUID.generate()})

      assert sample.status == "collected"
      assert data[field]["reactionOutcome"] == "CHANGED"

      save(%{
        fixture: "self/#{phase}",
        sample: sample,
        metrics: SqlCapture.counts(sample.queries)
      })

      consume_all("self/#{phase}")
    end

    refute Repo.exists?(
             from(n in Messaging.Model.Notice,
               where: n.article_id == ^article.id and n.user_id == ^actor.id and n.type == :upvote
             )
           )
  end

  for distribution <- [:hotspot, :distributed] do
    test "十个不同操作者 #{distribution} 的通知身份和合并成本" do
      {community, first, _, author} = mock_article(:post)

      targets =
        if unquote(distribution) == :hotspot,
          do: List.duplicate(first, 10),
          else: [first | for(_ <- 1..9, do: elem(mock_article(:post, community, author), 1))]

      actors = for _ <- 1..10, do: elem(db_insert(:user), 1)

      for {article, actor} <- Enum.zip(targets, actors) do
        assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
      end

      consume_all("10/multi/#{unquote(distribution)}")

      assert Repo.get_by!(Accounts.Model.Achievement, user_id: author.id).articles_upvotes_count ==
               10

      for {article, intended_actors} <-
            Enum.group_by(Enum.zip(targets, actors), &elem(&1, 0), &elem(&1, 1)) do
        ids = Enum.map(intended_actors, & &1.id) |> Enum.sort()

        notice =
          Repo.get_by!(Messaging.Model.Notice,
            article_id: article.id,
            user_id: author.id,
            type: :upvote
          )

        assert notice.from_users_count == length(ids)

        assert Repo.all(
                 from(a in Messaging.Model.NoticeActor,
                   where: a.notice_id == ^notice.id,
                   order_by: a.user_id,
                   select: a.user_id
                 )
               ) == ids
      end
    end
  end

  for size <- [1, 10, 100, 1_000], distribution <- [:hotspot, :distributed] do
    @tag size: size, distribution: distribution
    test "#{size} 条 #{distribution} 可靠事件的分批成本", %{size: size, distribution: distribution} do
      {community, first, _, author} = mock_article(:post)
      {:ok, actor} = db_insert(:user)
      count = if distribution == :hotspot, do: 1, else: min(size, 64)

      targets = [
        first | Enum.map(2..count//1, fn _ -> elem(mock_article(:post, community, author), 1) end)
      ]

      for index <- 0..(size - 1) do
        article = Enum.at(targets, rem(index, count))
        action = if rem(div(index, count), 2) == 0, do: :upvote, else: :undo_upvote
        assert {:ok, _} = apply(CMS.Interactions, action, [article, actor, Ecto.UUID.generate()])
      end

      label = "#{size}/#{distribution}"
      ids = Enum.map(targets, & &1.id)
      source = from(e in InteractionEvent, where: e.article_ref in ^ids)
      assert Repo.aggregate(source, :count) == size
      consume_all(label)
      assert Repo.aggregate(from(e in source, where: e.wakeup_pending), :count) == 0

      assert Repo.aggregate(
               from(t in ConsumerTodo,
                 where: t.target_ref in ^ids and t.status not in [:done, :terminated]
               ),
               :count
             ) == 0

      assert Repo.aggregate(
               from(p in ConsumerProgress,
                 where: p.target_ref in ^ids and p.requested > p.applied
               ),
               :count
             ) == 0

      adds = Repo.aggregate(from(e in source, where: e.action == :add), :count)
      assert_delivery(targets, actor, author, adds)
    end
  end

  defp assert_delivery(targets, actor, author, adds) do
    assert Repo.get_by!(Accounts.Model.Achievement, user_id: author.id).articles_upvotes_count ==
             adds

    for article <- targets do
      fact =
        Repo.aggregate(
          from(f in CMS.Model.ArticleUpvote, where: f.article_id == ^article.id),
          :count
        )

      assert Repo.one!(
               from(s in ReactionStats,
                 where: s.article_id == ^article.id and s.type == "upvote",
                 select: s.count
               )
             ) == fact

      notice =
        Repo.get_by!(Messaging.Model.Notice,
          article_id: article.id,
          user_id: author.id,
          type: :upvote
        )

      assert notice.from_users_count == 1

      assert Repo.aggregate(
               from(a in Messaging.Model.NoticeActor,
                 where: a.notice_id == ^notice.id and a.user_id == ^actor.id
               ),
               :count
             ) == 1
    end
  end

  defp consume_all(fixture) do
    roles = [
      dispatch: &InteractionDispatcher.dispatch/0,
      stats: &AsyncStats.run/0,
      preview: &MemberPreviews.run/0,
      analysis: fn -> Consumers.run(:analysis) end,
      ticket: fn -> Consumers.run(:ticket) end,
      achievement: fn -> Consumers.run(:achievement) end,
      notification: fn -> Consumers.run(:notification) end,
      search: fn -> Consumers.run(:search) end,
      cache: fn -> Consumers.run(:cache) end,
      ticket_repair: fn -> Consumers.run(:ticket_repair) end
    ]

    for {role, run} <- roles do
      drain(fixture, role, run, 1)
    end
  end

  defp drain(fixture, role, run, batch) do
    assert batch <= 100
    {{:ok, work}, sample} = SqlCapture.capture(Ecto.UUID.generate(), to_string(role), run)
    assert sample.status == "collected" or (sample.queries == [] and sample.unattributed == 0)

    save(%{
      fixture: fixture,
      role: role,
      batch: batch,
      empty: work in [0, []],
      metrics: SqlCapture.counts(sample.queries),
      sample: sample
    })

    if work not in [0, []], do: drain(fixture, role, run, batch + 1)
  end

  defp save(row) do
    File.write!(System.fetch_env!("INTERACTION_S2_COST_REPORT"), Jason.encode!(row) <> "\n", [
      :append
    ])
  end
end
