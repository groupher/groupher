defmodule GroupherServer.Test.Analysis.HourlySnapshotConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import GroupherServer.Support.Factory, only: [db_insert: 2]

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{Accounts, Analysis, CMS, Repo}
  alias Accounts.Model.User
  alias Analysis.{HourlySnapshots, Model.ArticleHourlySnapshot}
  alias CMS.Model.{Article, Author}

  test "同一小时被两个事务同时创建时，后提交的旧版本不能覆盖新末值" do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, {article, author}} =
        Repo.transact(fn ->
          # 测试需要真实提交，账号禁止物理删除，重复运行时共用同一测试身份。
          login = "hourly_snapshot_concurrency"

          {:ok, user} =
            case Repo.get_by(User, login: login) do
              nil -> db_insert(:user, login: login)
              user -> {:ok, user}
            end

          author = Repo.insert!(%Author{user_id: user.id})
          article = Repo.insert!(%Article{author_id: author.id, thread: :post})
          {:ok, {article, author}}
        end)

      try do
        bucket = ~U[2026-01-01 09:00:00Z]

        older = %{
          article_id: article.id,
          article_type: :post,
          metric: :upvote_added,
          occurred_at: DateTime.add(bucket, 1, :minute),
          interaction_revision: 7,
          total_after: 4
        }

        newer = %{
          older
          | metric: :upvote_removed,
            occurred_at: DateTime.add(bucket, 2, :minute),
            interaction_revision: 8,
            total_after: 3
        }

        owner = self()
        article_query = from(a in Article, where: a.id == ^article.id)

        assert {:ok, waiter} =
                 Repo.transact(fn ->
                   assert {:ok, :pass} = HourlySnapshots.publish!([newer])

                   waiter =
                     Task.async(fn ->
                       Sandbox.unboxed_run(Repo, fn ->
                         Repo.transact(fn ->
                           pid =
                             Repo.one!(select(article_query, [], fragment("pg_backend_pid()")))

                           send(owner, {:publishing_older, pid})
                           HourlySnapshots.publish!([older])
                         end)
                       end)
                     end)

                   assert_receive {:publishing_older, pid}, 10_000
                   assert_blocked!(article_query, pid, System.monotonic_time(:millisecond) + 5000)
                   {:ok, waiter}
                 end)

        assert {:ok, :pass} = Task.await(waiter, 10_000)

        assert [%{bucket_started_at: ^bucket, interaction_revision: 8, total_after: 3}] =
                 Repo.all(from(s in ArticleHourlySnapshot, where: s.article_id == ^article.id))
      after
        Repo.delete!(article)
        Repo.delete!(author)
      end
    end)
  end

  # PostgreSQL 确认第二个事务已等在同一唯一键上，第一个事务才可以提交。
  defp assert_blocked!(article_query, waiter, deadline) do
    query =
      select(
        article_query,
        [],
        fragment("pg_backend_pid() = ANY(pg_blocking_pids(?::int))", ^waiter)
      )

    unless Repo.one!(query) do
      assert System.monotonic_time(:millisecond) < deadline, "旧版本事务没有等在新版本事务上"
      assert_blocked!(article_query, waiter, deadline)
    end
  end
end
