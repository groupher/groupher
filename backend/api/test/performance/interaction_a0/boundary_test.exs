Code.require_file("../../../../../scripts/experiments/interaction-a0/boundary.exs", __DIR__)
Code.require_file("../../../../../scripts/experiments/interaction-a0/runtime.exs", __DIR__)

defmodule InteractionA0.BoundaryTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  import Phoenix.ConnTest
  import Plug.Conn
  import GroupherServer.Support.Factory
  import GroupherServer.Test.ConnSimulator
  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{ArticleBinding, ArticleUpvote, CommandReceipt}
  @endpoint InteractionA0.Endpoint
  @moduletag :performance
  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"

  setup_all do
    target = Application.fetch_env!(:groupher_server, :managed_database_target)
    assert target[:database] == "groupher_groupher_d6af7f10_d6af7f107ce11860_test"
    Sandbox.mode(Repo, :auto)

    try do
      Ecto.Migrator.up(Repo, 20_991_218_000_004, InteractionA0.BoundaryMigration, log: false)
      Ecto.Migrator.up(Repo, 20_991_218_000_005, InteractionA0.BackgroundMigration, log: false)
      Ecto.Migrator.up(Repo, 20_991_218_000_007, InteractionA0.JobsMigration, log: false)

      Ecto.Migrator.up(Repo, 20_991_219_000_011, InteractionA0.ConsumerProgressMigration,
        log: false
      )

      Ecto.Migrator.up(Repo, 20_991_219_000_014, InteractionA0.ConsumerFailureMetricsMigration,
        log: false
      )
    after
      Sandbox.mode(Repo, :manual)
    end

    cfg = Keyword.merge(Repo.config(), pool: DBConnection.ConnectionPool, pool_size: 6)
    Application.put_env(:groupher_server, InteractionA0.BackgroundRepo, cfg)
    on_exit(fn -> Application.delete_env(:groupher_server, InteractionA0.BackgroundRepo) end)
    start_supervised!({InteractionA0.BackgroundRepo, cfg})

    start_supervised!(
      {Oban,
       name: :a0_boundary_oban,
       repo: InteractionA0.BackgroundRepo,
       queues: [a0_boundary_dispatch: 1, a0_boundary_stats: 2, a0_boundary_preview: 1],
       plugins: false,
       testing: :disabled}
    )

    :ok
  end

  for group <- [:g0, :g1, :g2, :g3, :g4] do
    test "#{group} uses real GraphQL identity Gate Fact and Receipt" do
      Sandbox.unboxed_run(Repo, fn ->
        group = unquote(group)
        maybe_start_scanner(group)
        {:ok, owner} = new_user()
        {:ok, actor} = new_user()
        {:ok, community} = mock_community(owner)
        {_, article, _, _} = mock_article(:post, community, owner)
        binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)
        path = %{community: community.slug, thread: "POST", innerId: to_string(binding.inner_id)}
        command = Ecto.UUID.generate()
        add = request(group, actor, "UpvotePost", path, command)
        assert add["reactionOutcome"] == "CHANGED"
        assert add["commandId"] == command
        assert add["interactionState"]["viewerHasUpvoted"] == true

        assert Repo.exists?(
                 from(f in ArticleUpvote,
                   where: f.article_id == ^article.id and f.user_id == ^actor.id
                 )
               )

        assert Repo.exists?(
                 from(r in CommandReceipt,
                   where: r.command_id == ^command and r.initiator_key == ^to_string(actor.id)
                 )
               )

        verify_added(group, article, actor)
        verify_lost_stats_repair(group, article, actor, path)
        replay = request(group, actor, "UpvotePost", path, command)
        assert replay["reactionOutcome"] == "CHANGED"
        duplicate = request(group, actor, "UpvotePost", path, Ecto.UUID.generate())
        assert duplicate["reactionOutcome"] == "UNCHANGED"
        remove = request(group, actor, "UndoUpvotePost", path, Ecto.UUID.generate())
        assert remove["reactionOutcome"] == "CHANGED"
        assert remove["interactionState"]["viewerHasUpvoted"] == false

        count =
          Repo.aggregate(
            from(e in "a0_boundary_events", where: e.article_id == type(^article.id, Ecto.UUID)),
            :count
          )

        assert count == expected_events(group)
        verify_background(group, article, actor, path)
        assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(community.slug)
      end)
    end
  end

  test "anonymous rejection and event-stage failure leave no Fact Receipt or event" do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, owner} = new_user()
      {:ok, actor} = new_user()
      {:ok, community} = mock_community(owner)
      {_, article, _, _} = mock_article(:post, community, owner)
      binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)
      path = %{community: community.slug, thread: "POST", innerId: to_string(binding.inner_id)}

      document =
        File.read!(Path.join(System.fetch_env!("SCENARIO_GRAPHQL_DIR"), "UpvotePost.graphql"))

      for conn <- [
            simu_conn(:guest),
            simu_conn(:user, actor) |> put_private(:a0_fail_after_event, true)
          ] do
        command = Ecto.UUID.generate()

        response =
          conn
          |> put_private(:a0_group, :g2)
          |> post("/graphql", %{
            query: document,
            operationName: "UpvotePost",
            variables: %{article: path, commandId: command}
          })
          |> json_response(200)

        assert response["errors"] != [] and response["errors"] != nil

        refute Repo.exists?(
                 from(f in ArticleUpvote,
                   where: f.article_id == ^article.id and f.user_id == ^actor.id
                 )
               )

        refute Repo.exists?(from(r in CommandReceipt, where: r.command_id == ^command))

        assert Repo.aggregate(
                 from(e in "a0_boundary_events",
                   where: e.article_id == type(^article.id, Ecto.UUID)
                 ),
                 :count
               ) == 0
      end

      assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(community.slug)
    end)
  end

  test "real Fact delete insert concurrency and sequential toggles preserve exact receipts and events" do
    {article, actor, path, community} =
      Sandbox.unboxed_run(Repo, fn ->
        {:ok, owner} = new_user()
        {:ok, actor} = new_user()
        {:ok, community} = mock_community(owner)
        {_, article, _, _} = mock_article(:post, community, owner)
        binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)

        {article, actor,
         %{community: community.slug, thread: "POST", innerId: to_string(binding.inner_id)},
         community}
      end)

    sequential =
      for _ <- 1..20, op <- ["UpvotePost", "UndoUpvotePost"] do
        Sandbox.unboxed_run(Repo, fn ->
          result = request(:g2, actor, op, path, Ecto.UUID.generate())
          assert result["reactionOutcome"] == "CHANGED"
          result
        end)
      end

    races =
      1..40
      |> Task.async_stream(
        fn n ->
          op = if rem(n, 2) == 0, do: "UpvotePost", else: "UndoUpvotePost"
          id = Ecto.UUID.generate()

          {result, retries} =
            Sandbox.unboxed_run(Repo, fn -> request_with_retry(:g2, actor, op, path, id, 0) end)

          assert result["reactionOutcome"] in ["CHANGED", "UNCHANGED"]
          {op, id, result["reactionOutcome"], retries}
        end,
        max_concurrency: 12,
        timeout: 60_000
      )
      |> Enum.map(fn {:ok, result} -> result end)

    Sandbox.unboxed_run(Repo, fn ->
      before =
        Repo.aggregate(
          from(e in "a0_boundary_events",
            where: e.article_id == type(^article.id, Ecto.UUID)
          ),
          :count
        )

      assert before ==
               length(sequential) +
                 Enum.count(races, fn {_, _, outcome, _} -> outcome == "CHANGED" end)

      for {op, id, outcome, _} <- races do
        assert request(:g2, actor, op, path, id)["reactionOutcome"] == outcome
      end

      assert Repo.aggregate(
               from(e in "a0_boundary_events",
                 where: e.article_id == type(^article.id, Ecto.UUID)
               ),
               :count
             ) == before
    end)

    final =
      Sandbox.unboxed_run(Repo, fn ->
        request(:g2, actor, "UndoUpvotePost", path, Ecto.UUID.generate())
      end)

    refute final["interactionState"]["viewerHasUpvoted"]

    others =
      Sandbox.unboxed_run(Repo, fn ->
        for _ <- 1..40 do
          {:ok, other} = new_user()
          other
        end
      end)

    added =
      others
      |> Task.async_stream(
        fn other ->
          Sandbox.unboxed_run(Repo, fn ->
            request(:g2, other, "UpvotePost", path, Ecto.UUID.generate())
          end)
        end,
        max_concurrency: 12,
        timeout: 60_000
      )
      |> Enum.map(fn {:ok, result} -> result end)

    assert Enum.all?(added, &(&1["reactionOutcome"] == "CHANGED"))

    Sandbox.unboxed_run(Repo, fn ->
      assert Repo.aggregate(from(f in ArticleUpvote, where: f.article_id == ^article.id), :count) ==
               40

      refute Repo.exists?(
               from(s in "a0_boundary_stats", where: s.article_id == type(^article.id, Ecto.UUID))
             )

      expected_events =
        40 + Enum.count(races, fn {_, _, outcome, _} -> outcome == "CHANGED" end) +
          if(final["reactionOutcome"] == "CHANGED", do: 1, else: 0) + 40

      actual_events =
        Repo.aggregate(
          from(e in "a0_boundary_events",
            where: e.article_id == type(^article.id, Ecto.UUID)
          ),
          :count
        )

      assert actual_events == expected_events
      drain_real_g2(article.id)

      assert Repo.one(
               from(s in "a0_boundary_stats",
                 where: s.article_id == type(^article.id, Ecto.UUID),
                 select: %{
                   count: s.count,
                   card: fragment("rb64_cardinality(?)", s.user_ids),
                   members: fragment("rb64_to_array(?)", s.user_ids)
                 }
               )
             ) ==
               %{count: 40, card: 40, members: Enum.map(others, & &1.id) |> Enum.sort()}

      report = %{
        sequential_changes: 40,
        overlapping_commands: 40,
        overlapping_changes: Enum.count(races, fn {_, _, outcome, _} -> outcome == "CHANGED" end),
        admission_retries: Enum.sum(Enum.map(races, &elem(&1, 3))),
        independent_actors: 40,
        expected_events: expected_events,
        actual_events: actual_events,
        final_bitmap_count: 40
      }

      File.write!(
        System.get_env(
          "A0_BOUNDARY_RACE_REPORT",
          Path.expand("../../../../../.playwright/interaction-a0/boundary-races.json", __DIR__)
        ),
        Jason.encode!(report) <> "\n"
      )

      assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(community.slug)
    end)
  end

  defp drain_real_g2(target) do
    assert {:ok, n} = InteractionA0.Background.publish(:g2, target, 25)
    if n > 0, do: drain_real_g2(target)
  end

  defp maybe_start_scanner(group) when group in [:g3, :g4] do
    start_supervised!({InteractionA0.BackgroundScanner, group: group, poll_ms: 50})
  end

  defp maybe_start_scanner(_), do: :ok

  defp verify_lost_stats_repair(group, article, actor, path) when group in [:g3, :g4] do
    await_jobs_for(group, System.monotonic_time(:millisecond) + 10_000)

    revision =
      Repo.one(
        from(p in "a0_boundary_publications",
          where: p.article_id == type(^article.id, Ecto.UUID),
          select: p.revision
        )
      )

    {1, _} =
      Repo.delete_all(
        from(s in "a0_boundary_stats", where: s.article_id == type(^article.id, Ecto.UUID))
      )

    command = Ecto.UUID.generate()

    document =
      File.read!(Path.join(System.fetch_env!("SCENARIO_GRAPHQL_DIR"), "UpvotePost.graphql"))

    response =
      simu_conn(:user, actor)
      |> put_private(:a0_group, group)
      |> post("/graphql", %{
        query: document,
        operationName: "UpvotePost",
        variables: %{article: path, commandId: command}
      })
      |> json_response(200)

    assert response["errors"] != [] and response["errors"] != nil
    assert response["data"]["upvotePost"] == nil
    assert {:ok, 0} = InteractionA0.Background.rebuild(article.id)

    repaired =
      Repo.one(
        from(s in "a0_boundary_stats",
          where: s.article_id == type(^article.id, Ecto.UUID),
          select: %{
            revision: s.revision,
            count: s.count,
            cardinality: fragment("rb64_cardinality(?)", s.user_ids)
          }
        )
      )

    assert repaired.revision > revision
    assert repaired.count == 1 and repaired.cardinality == 1
    recovered = request(group, actor, "UpvotePost", path, command)
    assert recovered["reactionOutcome"] == "UNCHANGED"
    assert recovered["articleStats"]["upvotesCount"] == 1
    assert recovered["articleStats"]["interactionRevision"] == repaired.revision
  end

  defp verify_lost_stats_repair(_, _, _, _), do: :ok

  defp await_jobs_for(group, deadline) do
    name = Atom.to_string(group)

    pending =
      Repo.exists?(
        from(j in Oban.Job,
          where:
            j.queue in ["a0_boundary_dispatch", "a0_boundary_stats", "a0_boundary_preview"] and
              j.state in ["available", "scheduled", "executing", "retryable"] and
              fragment("?->>'group'", j.args) == ^name
        )
      )

    if pending do
      assert System.monotonic_time(:millisecond) < deadline

      receive do
      after
        25 -> :ok
      end

      await_jobs_for(group, deadline)
    end
  end

  defp verify_added(group, article, actor) when group in [:g3, :g4] do
    await_background(group, System.monotonic_time(:millisecond) + 10_000)

    assert Repo.one(
             from(s in "a0_boundary_stats",
               where: s.article_id == type(^article.id, Ecto.UUID),
               select: %{
                 count: s.count,
                 cardinality: fragment("rb64_cardinality(?)", s.user_ids),
                 included: fragment("? @> ?::bigint", s.user_ids, ^actor.id)
               }
             )
           ) == %{count: 1, cardinality: 1, included: true}

    if group == :g4 do
      assert [member] =
               Repo.one(
                 from(p in "a0_boundary_previews",
                   where: p.article_id == type(^article.id, Ecto.UUID),
                   select: p.members
                 )
               )

      assert member == %{
               "id" => actor.id,
               "user_id" => actor.id,
               "login" => actor.login,
               "nickname" => actor.nickname,
               "avatar" => actor.avatar
             }

      before = preview_state(article.id)
      request_preview_refresh(article.id)
      await_background(:g4, System.monotonic_time(:millisecond) + 10_000)
      unchanged = preview_state(article.id)
      assert unchanged.revision == before.revision
      assert unchanged.applied == before.applied + 1

      assert Repo.one(
               from(e in "a0_boundary_preview_publication_events",
                 where:
                   e.article_id == type(^article.id, Ecto.UUID) and
                     e.generation == ^unchanged.applied,
                 select: e.changed
               )
             ) == false

      # 受控资料变化只验证发布器，不冒充正式 Profile 命令已接入新待办。
      Repo.update_all(from(u in GroupherServer.Accounts.Model.User, where: u.id == ^actor.id),
        set: [nickname: "A0 preview profile"]
      )

      request_preview_refresh(article.id)
      await_background(:g4, System.monotonic_time(:millisecond) + 10_000)
      changed = preview_state(article.id)
      assert changed.revision == unchanged.revision + 1
      assert hd(changed.members)["nickname"] == "A0 preview profile"
    end
  end

  defp verify_added(_, _, _), do: :ok

  defp preview_state(id) do
    Repo.one!(
      from(p in "a0_boundary_previews",
        where: p.article_id == type(^id, Ecto.UUID),
        select: %{
          members: p.members,
          revision: p.revision,
          requested: p.requested,
          applied: p.applied
        }
      )
    )
  end

  defp request_preview_refresh(id) do
    Repo.update_all(
      from(p in "a0_boundary_previews", where: p.article_id == type(^id, Ecto.UUID)),
      inc: [requested: 1],
      set: [oldest_at: DateTime.utc_now()]
    )
  end

  defp verify_background(group, article, actor, path) when group in [:g3, :g4] do
    # 无新业务输入，依赖真实 Oban 和独立补扫自行结清。
    await_background(group, System.monotonic_time(:millisecond) + 10_000)

    assert Repo.one(
             from(s in "a0_boundary_stats",
               where: s.article_id == type(^article.id, Ecto.UUID),
               select: %{count: s.count, cardinality: fragment("rb64_cardinality(?)", s.user_ids)}
             )
           ) == %{count: 0, cardinality: 0}

    response = request(group, actor, "UndoUpvotePost", path, Ecto.UUID.generate())
    assert response["articleStats"]["upvotesCount"] == 0

    if group == :g4 do
      assert Repo.one(
               from(p in "a0_boundary_previews",
                 where: p.article_id == type(^article.id, Ecto.UUID),
                 select: %{members: p.members, requested: p.requested, applied: p.applied}
               )
             )
             |> then(fn p -> p.members == [] and p.requested == p.applied end)
    end
  end

  defp verify_background(_, _, _, _), do: :ok

  defp await_background(group, deadline) do
    if InteractionA0.Background.pending(group) > 0 do
      assert System.monotonic_time(:millisecond) < deadline

      receive do
      after
        25 -> :ok
      end

      await_background(group, deadline)
    end
  end

  defp expected_events(group) when group in [:g2, :g3, :g4], do: 2
  defp expected_events(_), do: 0

  defp new_user do
    key = Ecto.UUID.generate() |> String.replace("-", "")

    db_insert(
      :user,
      mock_attrs(:user, %{login: "a0" <> String.slice(key, 0, 16), email: key <> "@example.test"})
    )
  end

  defp request_with_retry(group, actor, operation, article, command, retries) do
    body = request_body(group, actor, operation, article, command)

    case body["errors"] do
      [error] ->
        assert error["extensions"]["code"] == 4635
        assert error["extensions"]["retryable"] == true
        refute Repo.exists?(from(r in CommandReceipt, where: r.command_id == ^command))
        assert retries < 10, "same Fact admission retry did not converge"
        Process.sleep(min(20, Integer.pow(2, retries)))
        request_with_retry(group, actor, operation, article, command, retries + 1)

      no_errors when no_errors in [nil, []] ->
        field = if operation == "UpvotePost", do: "upvotePost", else: "undoUpvotePost"
        {body["data"][field], retries}
    end
  end

  defp request(group, actor, operation, article, command) do
    body = request_body(group, actor, operation, article, command)
    assert body["errors"] in [nil, []], inspect(body)
    field = if operation == "UpvotePost", do: "upvotePost", else: "undoUpvotePost"
    body["data"][field]
  end

  defp request_body(group, actor, operation, article, command) do
    document =
      File.read!(Path.join(System.fetch_env!("SCENARIO_GRAPHQL_DIR"), operation <> ".graphql"))

    conn = simu_conn(:user, actor) |> put_private(:a0_group, group)

    conn =
      post(conn, "/graphql", %{
        query: document,
        operationName: operation,
        variables: %{article: article, commandId: command}
      })

    json_response(conn, 200)
  end
end
