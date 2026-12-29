defmodule GroupherServer.Test.CMS.Interactions.DispatcherReadinessTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{CMS, Jobs, Repo}
  alias CMS.Interactions.Model.{ConsumerProgress, ConsumerTodo, InteractionEvent}
  alias CMS.Interactions.Projection.AsyncStats
  alias CMS.Outbox.InteractionDispatcher

  setup do
    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})
    :ok
  end

  test "发现互动来源后恢复 200 ms 基础间隔，独立恢复任务保留空闲状态" do
    {_, article, _, actor} = mock_article(:post)
    assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
    assert {:noreply, 200} = InteractionDispatcher.handle_info(:dispatch, 4_000)

    roles = Repo.all(InteractionDispatcher.poll_query(DateTime.utc_now(:second)))
    assert {"dispatch", "scheduled"} in roles
    refute {"dispatch", "ready"} in roles

    assert {:noreply, 200} = InteractionDispatcher.handle_info(:dispatch, 4_000)
    assert {:noreply, 4_000} = InteractionDispatcher.handle_info(:ticket_recover, 4_000)
    assert {:noreply, 4_000} = InteractionDispatcher.handle_info(:search_reconcile, 4_000)
  end

  test "一次读取区分到期来源、逐事件待办、合并进度和独立修复" do
    {_, article, _, actor} = mock_article(:post)
    now = DateTime.utc_now(:second)
    later = DateTime.add(now, 20, :second)

    # 用独立时间窗口检查到期边界，避免其他测试留下的工作影响角色结果。
    before = ~U[2000-01-01 00:00:00Z]
    expires = DateTime.add(before, 1, :second)
    assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
    event = Repo.get_by!(InteractionEvent, article_ref: article.id)
    event = Repo.update!(Ecto.Changeset.change(event, available_at: expires))
    refute "dispatch" in ready(before)
    assert "dispatch" in ready(expires)

    Repo.update!(Ecto.Changeset.change(event, available_at: now))
    assert {:ok, _} = InteractionDispatcher.dispatch()
    handler = make_ref()
    :ok = :telemetry.attach(handler, [:groupher_server, :repo, :query], &record_query/4, self())
    roles = ready(later)
    :telemetry.detach(handler)
    assert_received :query
    refute_received :query
    assert ~w(analysis achievement notification preview stats ticket) -- roles == []

    assert {:ok, job} = Jobs.interaction_consume(:ticket)
    refute "ticket" in ready(later)

    Repo.update!(
      Ecto.Changeset.change(job, inserted_at: DateTime.add(DateTime.utc_now(), -61, :second))
    )

    assert "ticket" in ready(later)

    Repo.update!(Ecto.Changeset.change(job, state: "completed"))
    todos = from(t in ConsumerTodo, where: t.event_id == ^event.id)
    Repo.update_all(todos, set: [status: :claimed, lease_until: expires])
    refute "ticket" in ready(before)
    assert "ticket" in ready(expires)
    assert {:ok, _} = AsyncStats.repair(article.id)
    assert "stats" in ready(later)

    preview =
      from(p in ConsumerProgress, where: p.target_ref == ^article.id and p.consumer == "preview")

    Repo.update_all(preview, set: [status: :claimed, lease_until: expires])
    refute "preview" in ready(before)
    assert "preview" in ready(expires)
  end

  describe "独立就绪条件" do
    setup do
      # 只替换查询的表来源，保留实际 SQL 和绑定值。临时表随 Sandbox 事务回滚。
      for table <- ~w(interaction_events interaction_todos interaction_consumer_progress
                      interaction_publication_fences analysis_interaction_progress articles) do
        Repo.query!("CREATE TEMP TABLE #{table} (LIKE cms.#{table} INCLUDING ALL) ON COMMIT DROP")
      end

      Repo.query!(
        "CREATE TEMP TABLE oban_jobs (LIKE public.oban_jobs INCLUDING ALL) ON COMMIT DROP"
      )

      %{now: DateTime.utc_now(:second)}
    end

    test "仅统计修复可唤醒，已删除目标不能唤醒", %{now: now} do
      assert isolated_roles(now) == []

      fence = %{
        target_type: "article",
        target_ref: Ecto.UUID.generate(),
        type: "upvote",
        emotion: "fixed",
        repair_required: true,
        inserted_at: now,
        updated_at: now
      }

      Repo.insert_all(CMS.Interactions.Model.StatsPublicationFence, [fence], prefix: "pg_temp")
      assert isolated_roles(now) == ["stats"]

      Repo.query!(
        "UPDATE pg_temp.interaction_publication_fences SET deleted = true, deletion_revision = 0"
      )

      assert isolated_roles(now) == []
    end

    test "仅 Analysis 检查点缺失可唤醒，修复后或失败退避期内不唤醒", %{now: now} do
      {_, article, _, _} = mock_article(:post)

      Repo.query!("INSERT INTO pg_temp.articles SELECT * FROM cms.articles WHERE id = $1", [
        Ecto.UUID.dump!(article.id)
      ])

      progress = %{
        article_id: article.id,
        type: "upvote",
        emotion: "fixed",
        inserted_at: now,
        updated_at: now
      }

      Repo.insert_all(GroupherServer.Analysis.Model.InteractionProgress, [progress],
        prefix: "pg_temp"
      )

      assert isolated_roles(now) == ["analysis"]

      Repo.query!(
        "UPDATE pg_temp.analysis_interaction_progress SET failure_reason = 'retry', updated_at = now()"
      )

      assert isolated_roles(now) == []

      Repo.query!(
        "UPDATE pg_temp.analysis_interaction_progress SET updated_at = now() - interval '10 seconds'"
      )

      assert isolated_roles(now) == ["analysis"]
      Repo.query!("UPDATE pg_temp.analysis_interaction_progress SET published_until = now()")
      assert isolated_roles(now) == []
    end

    for role <- ~w(search cache ticket_repair) do
      test "单独到期的 #{role} 只唤醒自身", %{now: now} do
        expires = DateTime.add(now, 1, :second)
        insert_progress(unquote(role), expires)
        assert isolated_roles(now) == []
        assert isolated_roles(expires) == [unquote(role)]
        Repo.query!("UPDATE pg_temp.interaction_consumer_progress SET applied = requested")
        assert isolated_roles(expires) == []
      end
    end

    test "活跃 Job 只屏蔽对应角色，全部已调度时不重复唤醒", %{now: now} do
      {_, article, _, actor} = mock_article(:post)
      assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
      event = Repo.get_by!(InteractionEvent, article_ref: article.id)
      assert {:ok, _} = InteractionDispatcher.dispatch()

      Repo.query!(
        "INSERT INTO pg_temp.interaction_events SELECT * FROM cms.interaction_events WHERE id = $1",
        [Ecto.UUID.dump!(event.id)]
      )

      Repo.query!("UPDATE pg_temp.interaction_events SET wakeup_pending = true")

      Repo.query!(
        "INSERT INTO pg_temp.interaction_todos SELECT * FROM cms.interaction_todos WHERE event_id = $1",
        [Ecto.UUID.dump!(event.id)]
      )

      Repo.query!(
        "INSERT INTO pg_temp.interaction_consumer_progress SELECT * FROM cms.interaction_consumer_progress WHERE target_ref = $1 AND consumer IN ('stats','preview')",
        [article.id]
      )

      for role <- ~w(search cache ticket_repair), do: insert_progress(role, now)
      now = DateTime.utc_now(:second)

      roles =
        ~w(dispatch stats preview analysis ticket achievement notification search cache ticket_repair)

      assert Enum.sort(isolated_roles(now)) == Enum.sort(roles)

      for role <- roles do
        {:ok, job} =
          if role == "dispatch" do
            Jobs.interaction_dispatch()
          else
            Jobs.interaction_consume(String.to_existing_atom(role))
          end

        Repo.query!(
          "INSERT INTO pg_temp.oban_jobs SELECT * FROM public.oban_jobs WHERE id = $1",
          [job.id]
        )

        refute role in isolated_roles(now)
      end

      assert isolated_roles(now) == []
      assert Enum.sort(isolated_poll(now)) == Enum.sort(Enum.map(roles, &[&1, "scheduled"]))

      Repo.query!(
        "UPDATE pg_temp.oban_jobs SET state = 'completed' WHERE args->>'role' = 'cache'"
      )

      assert isolated_roles(now) == ["cache"]
      assert ["cache", "ready"] in isolated_poll(now)
    end
  end

  defp insert_progress(role, now) do
    row = %{
      consumer: role,
      target_type: "article",
      target_ref: Ecto.UUID.generate(),
      type: "upvote",
      emotion: "fixed",
      scope_ref: "stable",
      requested: 1,
      oldest_pending_at: now,
      available_at: now,
      inserted_at: now,
      updated_at: now
    }

    Repo.insert_all(ConsumerProgress, [row], prefix: "pg_temp")
  end

  defp isolated_roles(now) do
    for [role, "ready"] <- isolated_poll(now), do: role
  end

  defp isolated_poll(now) do
    {sql, params} = Repo.to_sql(:all, InteractionDispatcher.poll_query(now))

    sql =
      sql
      |> String.replace("\"cms\".", "pg_temp.")
      |> String.replace("\"oban_jobs\"", "pg_temp.oban_jobs")

    Repo.query!(sql, params).rows
  end

  defp record_query(_, _, _, owner) do
    if self() == owner, do: send(owner, :query)
  end

  defp ready(now) do
    for {role, "ready"} <- Repo.all(InteractionDispatcher.poll_query(now)), do: role
  end
end
