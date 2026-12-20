defmodule GroupherServer.Test.Performance.InteractionA8.FairnessTest do
  @moduledoc "使用隔离测试事务中的百万热点待办，测量普通目标的真实 Stats 领取与发布。"
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Interactions.Model.ReactionStats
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
    Repo.query!("SET LOCAL statement_timeout = '180s'")
    for _ <- 1..10, do: seed_backlog(hot.id, actor.id, 100_000)
    Repo.query!("SET LOCAL statement_timeout = '30s'")

    assert {:ok, _} = CMS.Interactions.upvote(ordinary, actor, Ecto.UUID.generate())
    assert {:ok, _} = InteractionDispatcher.dispatch()
    seed_backlog(hot.id, actor.id, 100)

    ref = make_ref()
    handler = {__MODULE__, ref}
    event = Repo.config()[:telemetry_prefix] ++ [:query]
    pid = self()

    :ok =
      :telemetry.attach(
        handler,
        event,
        fn _, _, metadata, _ ->
          if self() == pid and (metadata.query =~ "DISTINCT ON" or metadata.query =~ "LATERAL") do
            send(pid, {ref, metadata.query, metadata.params})
          end
        end,
        nil
      )

    try do
      {selection_us, {:ok, candidates}} = :timer.tc(fn -> InteractionQueue.targets("stats") end)
      assert Enum.any?(candidates, &(&1.target_ref == ordinary.id))

      assert_receive {^ref, query, params}, 1_000

      plan =
        Repo.query!("EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) " <> query, params, timeout: 120_000).rows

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
    after
      :telemetry.detach(handler)
    end
  end

  defp seed_backlog(article_id, actor_id, count) do
    result =
      Repo.query!(
        """
        WITH generated AS (
          INSERT INTO cms.interaction_events (
            id, operation_ref, suboperation_ref, target_type, stable_target_ref,
            article_thread, article_ref, type, emotion, action, fact_ref, identity_ref,
            rule_version, occurred_at, payload_version, wakeup_pending, available_at,
            inserted_at, updated_at
          )
          SELECT gen_random_uuid(), gen_random_uuid(), 'fairness', 'article', $1,
            'post', $2, 'upvote', 'fixed', CASE WHEN n % 2 = 0 THEN 'add' ELSE 'remove' END,
            n::text, $3, 1, CURRENT_TIMESTAMP - INTERVAL '1 second', 1, false,
            CURRENT_TIMESTAMP - INTERVAL '1 second', CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
          FROM generate_series(1, $4::integer) n
          RETURNING id
        )
        INSERT INTO cms.interaction_todos (
          event_id, consumer, subitem_ref, partition, target_type, target_ref,
          type, emotion, scope_ref, available_at, inserted_at, updated_at
        )
        SELECT id, 'stats', 'event', 0, 'article', $1, 'upvote', 'fixed', 'stable',
          CURRENT_TIMESTAMP - INTERVAL '1 second', CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
        FROM generated
        """,
        [article_id, Ecto.UUID.dump!(article_id), actor_id, count],
        timeout: 180_000
      )

    assert result.num_rows == count
  end
end
