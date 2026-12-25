defmodule GroupherServer.Test.Performance.InteractionA8.FairnessTest do
  @moduledoc "使用隔离测试事务中的百万热点待办，测量普通目标的真实 Stats 领取与发布。"
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Interactions.Model.{ConsumerTodo, InteractionEvent, ReactionStats}
  alias CMS.Interactions.Projection.AsyncStats
  alias CMS.Outbox.{InteractionDispatcher, InteractionQueue}

  @moduletag :performance
  @moduletag timeout: 300_000
  @moduletag skip: System.get_env("INTERACTION_A8_FAIRNESS") != "1"

  test "百万条同分区热点待办不占满普通目标的领取份额" do
    {community, hot, _, owner} = mock_article(:post)
    {_community, ordinary, _, _} = mock_article(:post, community, owner)
    {:ok, actor} = db_insert(:user)

    assert {:ok, _} = CMS.Interactions.upvote(hot, actor, Ecto.UUID.generate())
    assert {:ok, _} = InteractionDispatcher.dispatch()

    # Fixture generation may exceed the normal statement limit on a shared local host.
    # Keep the ordinary publication on the unchanged runtime limit.
    set_statement_timeout!("180s")
    for _ <- 1..10, do: seed_backlog(hot.id, actor.id, 100_000)
    set_statement_timeout!("30s")

    assert {:ok, _} = CMS.Interactions.upvote(ordinary, actor, Ecto.UUID.generate())
    assert {:ok, _} = InteractionDispatcher.dispatch()
    seed_backlog(hot.id, actor.id, 100)

    {selection_us, {:ok, candidates}} = :timer.tc(fn -> InteractionQueue.targets("stats") end)
    assert Enum.any?(candidates, &(&1.target_ref == ordinary.id))

    query = InteractionQueue.targets_query("stats", 25, DateTime.utc_now(:second))

    {:ok, plan} =
      Repo.explain(:all, query,
        analyze: true,
        buffers: true,
        format: :map,
        timeout: 120_000,
        wrap_in_transaction: false
      )

    {publication_us, {:ok, results}} = :timer.tc(fn -> AsyncStats.run() end)
    assert Enum.any?(results, &(&1.target_ref == ordinary.id))

    assert 1 ==
             Repo.one!(
               from(s in ReactionStats,
                 where: s.article_id == ^ordinary.id and s.type == "upvote",
                 select: s.count
               )
             )

    report = %{
      source: "synthetic durable stats backlog inside rollback-only test transaction",
      synthetic_hotspot_todos: 1_000_100,
      ordinary_targets: 1,
      selected_targets: length(candidates),
      selection_us: selection_us,
      stats_publication_us: publication_us,
      plan: plan
    }

    File.write!(
      System.fetch_env!("INTERACTION_A8_FAIRNESS_REPORT"),
      Jason.encode!(report, pretty: true)
    )

    assert publication_us <= 1_000_000
  end

  test "合成来源与 Todo 的集合准备和 EXPLAIN 可独立复核" do
    {_community, article, _, actor} = mock_article(:post)
    assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
    assert {:ok, _} = InteractionDispatcher.dispatch()
    seed_backlog(article.id, actor.id, 2)

    assert 2 ==
             Repo.aggregate(
               from(e in InteractionEvent,
                 where: e.article_ref == ^article.id and e.suboperation_ref == "fairness"
               ),
               :count
             )

    assert 3 ==
             Repo.aggregate(
               from(t in ConsumerTodo,
                 where: t.consumer == "stats" and t.target_ref == ^article.id
               ),
               :count
             )

    query = InteractionQueue.targets_query("stats", 25, DateTime.utc_now(:second))

    assert {:ok, [%{"Plan" => _}]} =
             Repo.explain(:all, query,
               analyze: true,
               buffers: true,
               format: :map,
               wrap_in_transaction: false
             )
  end

  defp set_statement_timeout!(value) do
    1 =
      Repo.one!(
        from(t in fragment("set_config('statement_timeout', ?, true)", ^value), select: 1)
      )
  end

  defp seed_backlog(article_id, actor_id, count) do
    now = DateTime.utc_now(:second)
    available = DateTime.add(now, -1)

    sources =
      from(n in fragment("generate_series(1, ?::integer)", ^count),
        select: %{
          id: fragment("gen_random_uuid()"),
          operation_ref: fragment("gen_random_uuid()"),
          suboperation_ref: type(^"fairness", :string),
          target_type: type(^"article", :string),
          stable_target_ref: type(^article_id, :string),
          article_thread: type(^"post", :string),
          article_ref: type(^article_id, Ecto.UUID),
          type: type(^"upvote", :string),
          emotion: type(^"fixed", :string),
          action: fragment("CASE WHEN ? % 2 = 0 THEN 'add' ELSE 'remove' END", n),
          fact_ref: fragment("?::text", n),
          identity_ref: type(^actor_id, :integer),
          rule_version: 1,
          occurred_at: type(^available, :utc_datetime),
          payload_version: 1,
          wakeup_pending: false,
          available_at: type(^available, :utc_datetime),
          inserted_at: type(^now, :utc_datetime),
          updated_at: type(^now, :utc_datetime)
        }
      )

    {^count, events} =
      Repo.insert_all(InteractionEvent, sources, returning: [:id], timeout: 180_000)

    ids = Enum.map(events, & &1.id)

    todos =
      from(e in fragment("unnest(?::uuid[])", type(^ids, {:array, Ecto.UUID})),
        select: %{
          event_id: fragment("?::uuid", e),
          consumer: type(^"stats", :string),
          subitem_ref: type(^"event", :string),
          partition: 0,
          target_type: type(^"article", :string),
          target_ref: type(^article_id, :string),
          type: type(^"upvote", :string),
          emotion: type(^"fixed", :string),
          scope_ref: type(^"stable", :string),
          available_at: type(^available, :utc_datetime),
          inserted_at: type(^now, :utc_datetime),
          updated_at: type(^now, :utc_datetime)
        }
      )

    assert {^count, _} = Repo.insert_all(ConsumerTodo, todos, timeout: 180_000)
  end
end
