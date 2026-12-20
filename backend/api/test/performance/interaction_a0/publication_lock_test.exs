Code.require_file("../../../../../scripts/experiments/interaction-a0/boundary.exs", __DIR__)
Code.require_file("../../../../../scripts/experiments/interaction-a0/runtime.exs", __DIR__)

defmodule InteractionA0.PublicationLockTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  import Phoenix.ConnTest
  import Plug.Conn
  import GroupherServer.Support.Factory
  import GroupherServer.Test.ConnSimulator
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.ArticleBinding
  alias InteractionA0.{Background, BackgroundRepo}
  @endpoint InteractionA0.Endpoint
  @moduletag :performance
  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"
  @moduletag timeout: 60_000

  setup_all do
    {:ok, runtime} = InteractionA0.Runtime.prepare()
    on_exit(fn -> InteractionA0.Runtime.restore(runtime) end)
    :ok
  end

  test "real commands commit while Stats mutex is held and workers read after locking" do
    {:ok, owner} = user()
    {:ok, actor} = user()
    {:ok, community} = mock_community(owner)
    {_, article, _, _} = mock_article(:post, community, owner)
    b = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)
    path = %{community: community.slug, thread: "POST", innerId: to_string(b.inner_id)}
    assert request(actor, "UpvotePost", path)["reactionOutcome"] == "CHANGED"
    assert {:ok, 1} = Background.publish(:g2, article.id)
    assert request(actor, "UndoUpvotePost", path)["reactionOutcome"] == "CHANGED"
    parent = self()

    old =
      Task.async(fn ->
        BackgroundRepo.checkout(fn ->
          pid = backend_pid()

          Background.publish(:g2, article.id, 1,
            locked: fn ->
              send(parent, {:old_locked, pid})

              receive do
                :continue -> :ok
              after
                10_000 -> raise "publication barrier expired"
              end
            end,
            before_commit: fn -> send(parent, {:old_publish_snapshot, snapshot(article.id)}) end
          )
        end)
      end)

    assert_receive {:old_locked, old_pid}, 10_000
    changed_at = System.monotonic_time(:microsecond)
    result = request(actor, "UpvotePost", path)
    foreground_us = System.monotonic_time(:microsecond) - changed_at
    assert result["reactionOutcome"] == "CHANGED"
    assert result["interactionState"]["viewerHasUpvoted"] == true
    refute Task.yield(old, 0)

    newer =
      Task.async(fn ->
        BackgroundRepo.checkout(fn ->
          pid = backend_pid()
          send(parent, {:new_backend, pid})
          started = System.monotonic_time(:microsecond)

          result =
            Background.publish(:g2, article.id, 1,
              locked: fn ->
                send(parent, {:new_acquired_us, System.monotonic_time(:microsecond) - started})
              end
            )

          result
        end)
      end)

    try do
      assert_receive {:new_backend, new_pid}, 10_000
      refute old_pid == new_pid
      wait = wait_for_blocking(old_pid, new_pid, System.monotonic_time(:millisecond) + 5000)
      assert wait.wait_us > 0
      send(old.pid, :continue)
      assert_receive {:old_publish_snapshot, %{count: 1, card: 1, revision: 2}}, 10_000
      assert {:ok, 1} = Task.await(old, 10_000)
      assert {:ok, 1} = Task.await(newer, 10_000)
      assert_receive {:new_acquired_us, acquisition_us}, 1000
      assert acquisition_us >= wait.wait_us
      assert snapshot(article.id) == %{count: 1, card: 1, revision: 3}

      assert Repo.aggregate(
               from(e in "a0_boundary_events",
                 where: e.article_id == type(^article.id, Ecto.UUID) and e.stats_applied == false
               ),
               :count
             ) == 0

      File.write!(
        System.fetch_env!("A0_PUBLICATION_LOCK_REPORT"),
        Jason.encode!(%{
          scope:
            "real GraphQL G2 writer with actual Stats publisher, direct controlled consumption; no Oban lease claim",
          foreground_completed_while_mutex_held_us: foreground_us,
          server_wait_lower_us: wait.wait_us,
          blocked_lock_type: wait.type,
          blocked_lock_mode: wait.mode,
          credential_acquisition_upper_us: acquisition_us,
          old_worker_count: 1,
          final_count: 1,
          final_revision: 3,
          changed_commands: 3,
          all_events_acknowledged: true
        }) <> "\n"
      )
    after
      Task.shutdown(old, :brutal_kill)
      Task.shutdown(newer, :brutal_kill)
      assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(community.slug)
    end
  end

  defp wait_for_blocking(holder, contender, deadline) do
    observed =
      Repo.one(
        from(l in "pg_locks",
          prefix: "pg_catalog",
          where: l.pid == ^contender and not l.granted and not is_nil(l.waitstart),
          where: fragment("? = ANY(pg_blocking_pids(?))", ^holder, l.pid),
          order_by: l.waitstart,
          limit: 1,
          select: %{
            type: l.locktype,
            mode: l.mode,
            wait_us:
              fragment(
                "(EXTRACT(EPOCH FROM clock_timestamp() - ?) * 1000000)::bigint",
                l.waitstart
              )
          }
        )
      )

    if observed && observed.wait_us > 0 do
      observed
    else
      assert System.monotonic_time(:millisecond) < deadline,
             "no actual credential lock wait observed"

      Process.sleep(5)
      wait_for_blocking(holder, contender, deadline)
    end
  end

  defp snapshot(id) do
    BackgroundRepo.one(
      from(s in "a0_boundary_stats",
        where: s.article_id == type(^id, Ecto.UUID),
        select: %{
          count: s.count,
          card: fragment("rb64_cardinality(?)", s.user_ids),
          revision: s.revision
        }
      )
    )
  end

  defp backend_pid do
    BackgroundRepo.one!(
      from(a in "pg_stat_activity", where: a.pid == fragment("pg_backend_pid()"), select: a.pid)
    )
  end

  defp request(actor, operation, path) do
    body =
      simu_conn(:user, actor)
      |> put_private(:a0_group, :g2)
      |> post("/graphql", %{
        query:
          File.read!(
            Path.join(System.fetch_env!("SCENARIO_GRAPHQL_DIR"), operation <> ".graphql")
          ),
        operationName: operation,
        variables: %{article: path, commandId: Ecto.UUID.generate()}
      })
      |> json_response(200)

    assert body["errors"] in [nil, []], inspect(body)
    body["data"][if(operation == "UpvotePost", do: "upvotePost", else: "undoUpvotePost")]
  end

  defp user do
    key = Ecto.UUID.generate() |> String.replace("-", "")

    db_insert(
      :user,
      mock_attrs(:user, %{login: "l" <> String.slice(key, 0, 17), email: key <> "@example.test"})
    )
  end
end
