defmodule GroupherServer.Test.CMS.Interactions.AsyncModelTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.{CMS, Repo}

  alias CMS.Interactions.Model.{
    ConsumerTodo,
    InteractionEvent,
    StatsPublicationFence,
    ReactionStats
  }

  test "有效事件与消费子项按各自身份唯一" do
    {_community, article, _, actor} = mock_article(:post)
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    attrs = %{
      operation_ref: Ecto.UUID.generate(),
      suboperation_ref: "article_upvote/1/add",
      target_type: :article,
      stable_target_ref: article.id,
      article_thread: "post",
      article_ref: article.id,
      type: :upvote,
      emotion: "fixed",
      action: :add,
      fact_ref: "article_upvote/1",
      identity_ref: actor.id,
      rule_version: 1,
      occurred_at: now,
      payload_version: 1,
      available_at: now
    }

    {:ok, event} =
      assert_sql("interaction_events", fn ->
        Repo.insert(InteractionEvent.changeset(%InteractionEvent{}, attrs))
      end)

    assert {:error, _} =
             Repo.insert(InteractionEvent.changeset(%InteractionEvent{}, attrs), mode: :savepoint)

    todo = %{
      event_id: event.id,
      consumer: "stats",
      subitem_ref: "fixed",
      target_type: "article",
      target_ref: article.id,
      type: "upvote",
      emotion: "fixed",
      scope_ref: "stable",
      available_at: now,
      inserted_at: now,
      updated_at: now
    }

    assert {1, _} =
             assert_sql("interaction_todos", fn ->
               Repo.insert_all(ConsumerTodo, [todo], on_conflict: :nothing)
             end)

    assert {0, _} = Repo.insert_all(ConsumerTodo, [todo], on_conflict: :nothing)
    assert Repo.aggregate(from(t in ConsumerTodo, where: t.event_id == ^event.id), :count) == 1
  end

  test "未发布目标没有伪零行，统计空集合具有正版本及独立凭证" do
    {_community, article, _, _actor} = mock_article(:post)
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    refute Repo.exists?(from(s in ReactionStats, where: s.article_id == ^article.id))

    fence = %StatsPublicationFence{
      target_type: "article",
      target_ref: article.id,
      type: "upvote",
      emotion: "fixed",
      latest_revision: 1
    }

    assert {:ok, persisted} = Repo.insert(fence)

    source =
      from(a in GroupherServer.CMS.Model.Article,
        where: a.id == ^article.id,
        select: %{
          article_id: a.id,
          target_type: "article",
          type: "upvote",
          emotion: "fixed",
          user_ids: fragment("'{}'::roaringbitmap64"),
          count: 0,
          revision: 1,
          published_at: type(^now, :utc_datetime)
        }
      )

    assert {1, _} =
             assert_sql("interaction_reaction_stats", fn ->
               Repo.insert_all(ReactionStats, source)
             end)

    assert %{count: 0, revision: 1} =
             Repo.one!(
               from(s in ReactionStats,
                 where: s.article_id == ^article.id,
                 select: map(s, [:count, :revision])
               )
             )

    assert {1, _} = Repo.delete_all(from(s in ReactionStats, where: s.article_id == ^article.id))
    assert %{latest_revision: 1} = Repo.get!(StatsPublicationFence, persisted.id)
  end

  defp assert_sql(table, operation) do
    reference = make_ref()
    handler = {__MODULE__, reference}
    event = Keyword.fetch!(Repo.config(), :telemetry_prefix) ++ [:query]

    :ok =
      :telemetry.attach(
        handler,
        event,
        fn _, _, metadata, {pid, ref} ->
          if self() == pid do
            send(pid, {ref, metadata.query})
          end
        end,
        {self(), reference}
      )

    try do
      result = operation.()
      assert_receive {^reference, query}
      assert query =~ "INSERT INTO"
      assert query =~ table
      result
    after
      :telemetry.detach(handler)
    end
  end
end
