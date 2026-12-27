defmodule GroupherServer.Test.Mutation.CommentContributionReplayTest do
  use GroupherServer.TestMate, async: false

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{Analysis, CMS, Performance}
  alias Analysis.Contribution.Model.UserContribute
  alias Performance.SqlCapture

  test "GraphQL 同一非 Post 顶层评论与回复各只计一次" do
    {conn, actor, community, article, create} = fixture()

    first = gq_mutation(conn, S.Comment.m(:create_comment), create)
    assert gq_mutation(conn, S.Comment.m(:create_comment), create) == first

    comment =
      Repo.get_by!(CMS.Model.Comment,
        article_id: article.id,
        inner_id: first["comment"]["innerId"]
      )

    reply = %{
      comment: comment_path(community, article, :changelog, comment),
      body: mock_comment("one reply contribution"),
      commandId: Ecto.UUID.generate()
    }

    {replied, first_sql} =
      SqlCapture.capture("comment_contribution", "reply", fn ->
        gq_mutation(conn, S.Comment.m(:reply_comment), reply)
      end)

    {replayed, replay_sql} =
      SqlCapture.capture("comment_contribution", "reply_replay", fn ->
        gq_mutation(conn, S.Comment.m(:reply_comment), reply)
      end)

    assert replied == replayed

    reply_id =
      Repo.get_by!(CMS.Model.Comment,
        article_id: article.id,
        inner_id: replied["comment"]["innerId"]
      ).id
      |> to_string()

    assert Repo.aggregate(
             from(event in CMS.Outbox.Event,
               where: event.event == "comment.replied" and event.resource_id == ^reply_id
             ),
             :count
           ) == 1

    assert Enum.any?(first_sql.queries, &contribution_write?/1)
    refute Enum.any?(replay_sql.queries, &contribution_write?/1)

    IO.inspect(
      for(sample <- [first_sql, replay_sql], do: {length(sample.queries), sample.elapsedUs}),
      label: "comment reply and replay SQL {count, elapsed_us}"
    )

    assert count(actor) == 2

    another_reply = %{reply | commandId: Ecto.UUID.generate()}
    next = gq_mutation(conn, S.Comment.m(:reply_comment), another_reply)
    refute next["comment"]["innerId"] == replied["comment"]["innerId"]
    assert count(actor) == 3
  end

  test "评论、贡献和凭据随命令所在事务回滚，重试可正常落账" do
    {conn, actor, _community, article, create} = fixture()

    assert {:error, {:interrupted, inner_id}} =
             Repo.transact(fn ->
               result = gq_mutation(conn, S.Comment.m(:create_comment), create)
               assert count(actor) == 1
               Repo.rollback({:interrupted, result["comment"]["innerId"]})
             end)

    refute Repo.get_by(CMS.Model.Comment, article_id: article.id, inner_id: inner_id)

    assert count(actor) == 0
    first = gq_mutation(conn, S.Comment.m(:create_comment), create)
    assert gq_mutation(conn, S.Comment.m(:create_comment), create) == first
    assert count(actor) == 1
  end

  @tag :committed
  @tag skip: System.get_env("TEST_COMMENT_CONTRIBUTION_ISOLATED") != "1"
  test "独立连接同时提交同一真实回复只计一次" do
    Sandbox.unboxed_run(Repo, fn ->
      {conn, actor, community, article, create} = fixture()
      first = gq_mutation(conn, S.Comment.m(:create_comment), create)

      comment =
        Repo.get_by!(CMS.Model.Comment,
          article_id: article.id,
          inner_id: first["comment"]["innerId"]
        )

      reply = %{
        comment: comment_path(community, article, :changelog, comment),
        body: mock_comment("concurrent reply"),
        commandId: Ecto.UUID.generate()
      }

      parent = self()

      tasks =
        for _ <- 1..2 do
          Task.async(fn ->
            Sandbox.unboxed_run(Repo, fn ->
              send(parent, {:ready, self()})
              assert_receive :submit, 5_000
              gq_mutation(conn, S.Comment.m(:reply_comment), reply)
            end)
          end)
        end

      for %{pid: pid} <- tasks do
        assert_receive {:ready, ^pid}, 5_000
      end

      Enum.each(tasks, &send(&1.pid, :submit))

      assert [%{"comment" => %{"innerId" => inner_id}} = first_reply, second_reply] =
               Task.await_many(tasks, 20_000)

      assert first_reply == second_reply

      assert Repo.get_by!(CMS.Model.Comment, article_id: article.id, inner_id: inner_id)
      assert count(actor) == 2
    end)
  end

  defp fixture do
    {community, article, _, _} = mock_article(:changelog)
    {:ok, actor} = db_insert(:user)

    create = %{
      article: article_path(community, article, :changelog),
      body: mock_comment("one contribution"),
      commandId: Ecto.UUID.generate()
    }

    {simu_conn(:user, actor), actor, community, article, create}
  end

  defp contribution_write?(query) do
    query.source == "user_contributes" and query.verb in ["INSERT", "UPDATE"]
  end

  defp count(actor) do
    case Repo.get_by(UserContribute, user_id: actor.id, date: Helper.Datetime.today()) do
      nil -> 0
      contribution -> contribution.count
    end
  end
end
