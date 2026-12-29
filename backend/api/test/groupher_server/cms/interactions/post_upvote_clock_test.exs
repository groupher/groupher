defmodule GroupherServer.Test.CMS.Interactions.PostUpvoteClockTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  import GroupherServer.Support.Factory, only: [mock_article: 1]
  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{CMS, Repo}
  alias CMS.Interactions.Model.{ReactionStats, InteractionEvent}
  alias CMS.Interactions.Projection.AsyncStats
  alias CMS.Outbox.InteractionDispatcher

  test "前台点赞不等待已发布统计行，来源时间与后续独立发布均可核对" do
    Sandbox.unboxed_run(Repo, fn ->
      {community, article, _, actor} = mock_article(:post)
      assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
      assert {:ok, _} = InteractionDispatcher.dispatch()
      assert {:ok, _} = AsyncStats.publish([article.id])
      assert {:ok, _} = CMS.Interactions.undo_upvote(article, actor, Ecto.UUID.generate())
      stats = from(s in ReactionStats, where: s.article_id == ^article.id and s.type == "upvote")
      parent = self()

      holder =
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            Repo.transact_result(fn ->
              Repo.one!(from(s in stats, select: s.id, lock: "FOR UPDATE"))
              send(parent, {:locked, self()})

              receive do
                :release -> {:ok, :done}
              after
                10_000 -> {:error, :barrier_timeout}
              end
            end)
          end)
        end)

      assert_receive {:locked, pid}, 3_000

      try do
        writer =
          Task.async(fn ->
            Sandbox.unboxed_run(Repo, fn ->
              CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
            end)
          end)

        assert {:ok, {:ok, _}} = Task.yield(writer, 3_000)
        events = Repo.all(from(e in InteractionEvent, where: e.article_ref == ^article.id))
        assert length(events) == 3
        assert Enum.all?(events, &match?(%DateTime{}, &1.occurred_at))
      after
        send(pid, :release)
      end

      assert {:ok, :done} = Task.await(holder)
      assert {:ok, _} = InteractionDispatcher.dispatch()
      assert {:ok, _} = AsyncStats.publish([article.id])
      assert 1 == Repo.one!(select(stats, [s], s.count))
      assert {:ok, _} = CMS.Interactions.MemberPreviews.run()
      assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(community.slug)
    end)
  end
end
