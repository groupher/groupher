defmodule GroupherServer.Test.CMS.Interactions.AsyncPublicationTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, Repo, Test}
  alias Test.CIPhase

  setup context do
    CIPhase.track(context, "async-publication.test")
  end

  import Ecto.Query
  require GroupherServer.CMS.Model.Interaction.RoaringBitmap

  alias CMS.Interactions.Model.{ConsumerTodo, Publication, StatsPublicationFence, ReactionStats}
  alias CMS.Interactions.Projection.AsyncStats
  alias CMS.Model.Interaction.RoaringBitmap
  alias CMS.Outbox.InteractionDispatcher

  test "八目标集合发布、精确确认、增量撤赞及缺行修复" do
    targets =
      for _ <- 1..8 do
        {_community, post, _, actor} = mock_article(:post)
        assert {:ok, _} = CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())
        {post, actor}
      end

    ids = Enum.map(targets, fn {post, _} -> post.id end)
    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 8
    assert {:ok, published} = AsyncStats.publish(ids)
    assert length(published) == 8

    for {post, actor} <- targets do
      assert %{count: 1, revision: 1, member: true} = stats(post.id, actor.id)
      assert %{latest_revision: 1} = Repo.get_by!(StatsPublicationFence, target_ref: post.id)
      assert %{event_refs: [_]} = Repo.get_by!(Publication, target_ref: post.id, revision: 1)
      assert {:ok, _} = CMS.Interactions.undo_upvote(post, actor, Ecto.UUID.generate())
    end

    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 8
    {{:ok, published}, queries} = capture_queries(fn -> AsyncStats.publish(ids) end)
    assert length(published) == 8

    for table <- [
          "interaction_reaction_stats",
          "interaction_publication_fences",
          "interaction_todos"
        ] do
      assert Enum.count(queries, &String.starts_with?(&1, ~s(UPDATE "cms"."#{table}"))) == 1
    end

    assert 16 ==
             Repo.aggregate(
               from(t in ConsumerTodo,
                 where: t.target_ref in ^ids and t.consumer == "stats" and t.status == :done
               ),
               :count
             )

    for {post, actor} <- targets do
      assert %{count: 0, revision: 2, member: false} = stats(post.id, actor.id)
    end

    [{post, actor} | _] = targets
    assert {1, _} = Repo.delete_all(from(s in ReactionStats, where: s.article_id == ^post.id))
    assert {:ok, :scheduled} = AsyncStats.repair(post.id)
    assert {:ok, _} = AsyncStats.run()
    assert %{count: 0, revision: 3, member: false} = stats(post.id, actor.id)

    assert %{latest_revision: 3, repair_required: false} =
             Repo.get_by!(StatsPublicationFence, target_ref: post.id)
  end

  @tag timeout: 120_000
  test "100 个 Stats 目标其中一项发布损坏不阻塞其余 99 项" do
    {articles, actor} =
      CIPhase.measure("async-publication.100.fixture", fn ->
        {community, first, _, owner} = mock_article(:post)
        {:ok, actor} = db_insert(:user)
        articles = [first | for(_ <- 1..99, do: elem(mock_article(:post, community, owner), 1))]
        {articles, actor}
      end)

    ids = Enum.map(articles, & &1.id)
    bad = Enum.at(ids, 49)

    CIPhase.measure("async-publication.100.commands", fn ->
      for article <- articles,
          do: assert({:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate()))
    end)

    assert {:ok, count} =
             CIPhase.measure("async-publication.100.dispatch", &InteractionDispatcher.dispatch/0)

    assert count >= 100

    GroupherServer.Test.StatsPublicationFaultFixture.with_failure(bad, fn ->
      CIPhase.measure("async-publication.99.failure-isolation", fn ->
        for _ <- 1..6, do: assert({:ok, _} = AsyncStats.run())
      end)

      assert Repo.aggregate(
               from(s in ReactionStats,
                 where: s.article_id in ^ids and s.type == "upvote" and s.count == 1
               ),
               :count
             ) == 99

      assert %{status: :pending} = Repo.get_by!(ConsumerTodo, target_ref: bad, consumer: "stats")

      progress =
        Repo.get_by!(CMS.Interactions.Model.ConsumerProgress, target_ref: bad, consumer: "stats")

      assert progress.attempts >= 1
    end)

    Repo.update_all(
      from(p in CMS.Interactions.Model.ConsumerProgress,
        where: p.target_ref == ^bad and p.consumer == "stats"
      ),
      set: [available_at: DateTime.utc_now(:second)]
    )

    assert {:ok, _} = CIPhase.measure("async-publication.1.recovery", &AsyncStats.run/0)
    assert %{count: 1} = stats(bad, actor.id)
    assert %{status: :done} = Repo.get_by!(ConsumerTodo, target_ref: bad, consumer: "stats")
  end

  test "Stats 版本 120 丢失时拒绝伪零并在修复后推进至 121" do
    {_community, post, _, owner} = mock_article(:post)
    assert {:ok, _} = CMS.Interactions.upvote(post, owner, Ecto.UUID.generate())
    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, _} = AsyncStats.publish([post.id])

    Repo.update_all(
      from(f in StatsPublicationFence, where: f.target_ref == ^post.id and f.type == "upvote"),
      set: [latest_revision: 120]
    )

    Repo.update_all(
      from(s in ReactionStats, where: s.article_id == ^post.id and s.type == "upvote"),
      set: [revision: 120]
    )

    assert %{upvotes_count: 1, interaction_revision: 120} = CMS.Interactions.public_state(post)

    Repo.delete_all(
      from(s in ReactionStats, where: s.article_id == ^post.id and s.type == "upvote")
    )

    assert {:error, _} = CMS.Interactions.public_state(post)
    assert {:error, _} = CMS.Interactions.viewer_state(post, owner)

    assert {:ok, :scheduled} = AsyncStats.repair(post.id)
    assert {:ok, _} = AsyncStats.run()
    assert %{upvotes_count: 1, interaction_revision: 121} = CMS.Interactions.public_state(post)
  end

  test "真实 GraphQL 命令立即确认私人状态，独立公开发布后刷新" do
    {community, article, _, actor} = mock_article(:post)

    variables = %{
      article: %{
        community: community.slug,
        thread: "POST",
        inner_id: article_inner_id(article, community)
      },
      commandId: Ecto.UUID.generate()
    }

    conn = simu_conn(:user, actor)
    result = gq_mutation(conn, S.Article.m(:upvote_article_with_command_id, :post), variables)
    assert result["reactionOutcome"] == "CHANGED"
    assert get_in(result, ["interactionState", "viewerHasUpvoted"])
    assert result["articleStats"]["upvotesCount"] == 0
    assert %{upvote_preview_pending: true} = CMS.Interactions.public_state(article)

    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 1
    assert {:ok, _} = AsyncStats.run()
    assert {:ok, _} = CMS.Interactions.MemberPreviews.AsyncPreview.run()

    replay =
      gq_mutation(
        simu_conn(:user, actor),
        S.Article.m(:upvote_article_with_command_id, :post),
        variables
      )

    assert replay["articleStats"]["upvotesCount"] == 1
    assert get_in(replay, ["interactionState", "viewerHasUpvoted"])
    assert replay["reactionOutcome"] == "CHANGED"

    assert %{
             latest_upvoted_users: [%{id: id}],
             upvote_preview_pending: false,
             upvote_preview_revision: 1
           } = CMS.Interactions.public_state(article)

    assert id == actor.id
  end

  defp capture_queries(operation) do
    ref = make_ref()
    handler = {__MODULE__, ref}
    event = Keyword.fetch!(Repo.config(), :telemetry_prefix) ++ [:query]

    :ok =
      :telemetry.attach(
        handler,
        event,
        fn _, _, metadata, {pid, reference} ->
          if self() == pid do
            send(pid, {reference, metadata.query})
          end
        end,
        {self(), ref}
      )

    try do
      result = operation.()
      {result, drain(ref, [])}
    after
      :telemetry.detach(handler)
    end
  end

  defp drain(ref, queries) do
    receive do
      {^ref, query} -> drain(ref, [query | queries])
    after
      0 -> Enum.reverse(queries)
    end
  end

  defp stats(article_id, actor_id) do
    Repo.one!(
      from(s in ReactionStats,
        where: s.article_id == ^article_id,
        select: %{
          count: s.count,
          revision: s.revision,
          member: RoaringBitmap.contains(s.user_ids, ^actor_id)
        }
      )
    )
  end
end
