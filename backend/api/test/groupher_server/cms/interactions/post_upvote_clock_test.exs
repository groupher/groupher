defmodule GroupherServer.Test.CMS.Interactions.PostUpvoteClockTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import GroupherServer.Support.Factory, only: [mock_article: 1]

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{Analysis, CMS, Repo}
  alias CMS.Model.{Article, PostReactionInfo}

  test "首建竞争事务回滚、已有行被占用，点赞都在获得写锁后记时" do
    Sandbox.unboxed_run(Repo, fn ->
      {community, article, _, actor} = mock_article(:post)
      owner = self()
      target = from(a in Article, where: a.id == ^article.id)

      try do
        for revision <- [1, 3] do
          assert {:error, {:release, waiter, earliest}} =
                   Repo.transact(fn ->
                     if revision == 1 do
                       Repo.insert!(%PostReactionInfo{article_id: article.id})
                     else
                       Repo.one!(
                         from(r in PostReactionInfo,
                           where: r.article_id == ^article.id,
                           select: r.id,
                           lock: "FOR UPDATE"
                         )
                       )
                     end

                     waiter =
                       Task.async(fn ->
                         Sandbox.unboxed_run(Repo, fn ->
                           Repo.transact(fn ->
                             pid = Repo.one!(select(target, [], fragment("pg_backend_pid()")))
                             send(owner, {:voting, pid})
                             CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
                           end)
                         end)
                       end)

                     assert_receive {:voting, pid}, 5_000

                     observed =
                       wait_for_block!(target, pid, System.monotonic_time(:millisecond) + 3000)

                     earliest = observed |> DateTime.truncate(:second) |> DateTime.add(1, :second)

                     # 字段精度为秒。跨过下一个数据库整秒再解锁，才能区分等待前后的取值。
                     wait_us = DateTime.diff(earliest, observed, :microsecond)
                     Process.sleep(div(wait_us + 999, 1000))
                     {:error, {:release, waiter, earliest}}
                   end)

          assert {:ok, _} = Task.await(waiter, 10_000)

          info =
            Repo.one!(
              from(r in PostReactionInfo,
                where: r.article_id == ^article.id,
                select: map(r, [:upvotes_count, :interaction_revision, :interaction_snapshot_at])
              )
            )

          assert info.interaction_revision == revision
          assert info.upvotes_count == 1
          assert DateTime.compare(info.interaction_snapshot_at, earliest) in [:eq, :gt]

          event =
            Repo.get_by!(Analysis.Model.MetricEvent,
              article_id: article.id,
              interaction_revision: revision
            )

          assert event.occurred_at == info.interaction_snapshot_at
          assert event.total_after == 1

          assert {:ok, _} = CMS.Interactions.undo_upvote(article, actor, Ecto.UUID.generate())
        end
      after
        assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(community.slug)
      end
    end)
  end

  defp wait_for_block!(target, pid, deadline) do
    query =
      select(target, [], {
        fragment("pg_backend_pid() = ANY(pg_blocking_pids(?::int))", ^pid),
        type(fragment("clock_timestamp()"), :utc_datetime_usec)
      })

    case Repo.one!(query) do
      {true, observed} ->
        observed

      {false, _} ->
        assert System.monotonic_time(:millisecond) < deadline, "点赞未等在计数行上"
        wait_for_block!(target, pid, deadline)
    end
  end
end
