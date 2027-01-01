defmodule GroupherServer.Test.CMS.Interactions.DispatcherReadinessTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{Analysis, CMS, Jobs, Repo}
  alias Analysis.Model.InteractionProgress

  alias CMS.Interactions.Model.{
    ConsumerProgress,
    ConsumerTodo,
    InteractionEvent,
    StatsPublicationFence
  }

  alias CMS.Interactions.Projection.AsyncStats
  alias CMS.Outbox.InteractionDispatcher

  @before_queue ~U[2000-01-01 00:00:00Z]

  setup do
    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})
    # 历史探测同样会看到后来插入的 Job。在 Sandbox 内将已有互动任务移出
    # 最早探测的去重窗口，保留本用例新登记的 Job，事务结束后自动回滚。
    workers =
      Enum.map([Jobs.InteractionDispatch, Jobs.InteractionConsume], &Oban.Worker.to_string/1)

    cutoff = DateTime.add(@before_queue, -60, :second)

    Repo.update_all(
      from(j in Oban.Job,
        where: j.worker in ^workers and j.inserted_at > ^cutoff,
        where: j.state in ~w(available scheduled executing retryable)
      ),
      set: [inserted_at: cutoff]
    )

    :ok
  end

  test "发现互动来源后恢复 200 ms 基础间隔，独立恢复任务保留空闲状态" do
    {_, article, _, actor} = mock_article(:post)
    assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
    state = %InteractionDispatcher{empty_delay: 4_000}
    assert {:noreply, %{empty_delay: 200}} = InteractionDispatcher.handle_info(:dispatch, state)

    roles = Repo.all(InteractionDispatcher.poll_query(DateTime.utc_now(:second)))
    assert {"dispatch", "scheduled"} in roles
    refute {"dispatch", "ready"} in roles

    assert {:noreply, %{empty_delay: 200}} = InteractionDispatcher.handle_info(:dispatch, state)
    assert {:noreply, ^state} = InteractionDispatcher.handle_info(:ticket_recover, state)
    assert {:noreply, reconciled} = InteractionDispatcher.handle_info(:search_reconcile, state)
    assert reconciled.empty_delay == 4_000
    assert reconciled.search_reconcile_ms == 30_000
    assert Process.read_timer(reconciled.search_reconcile_timer) in 29_000..30_000
    assert Process.cancel_timer(reconciled.search_reconcile_timer) in 1..30_000
    refute_received :search_reconcile
  end

  test "一次读取区分到期来源、逐事件待办、合并进度和独立修复" do
    {_, article, _, actor} = mock_article(:post)
    now = DateTime.utc_now(:second)
    later = DateTime.add(now, 20, :second)

    # 用独立时间窗口检查到期边界，避免其他测试留下的工作影响角色结果。
    before = @before_queue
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
      %{now: DateTime.utc_now(:second)}
    end

    test "仅统计修复可唤醒，已删除目标不能唤醒" do
      fence =
        Repo.insert!(%StatsPublicationFence{
          target_type: "article",
          target_ref: Ecto.UUID.generate(),
          type: "upvote",
          emotion: "fixed",
          repair_required: true
        })

      # 修复标记不受普通队列到期时间限制，单独按夹具身份核对资格。
      eligible = from(f in AsyncStats.repairs_query(@before_queue), where: f.id == ^fence.id)
      assert Repo.exists?(eligible)
      assert "stats" in ready(@before_queue)
      Repo.update!(Ecto.Changeset.change(fence, deleted: true, deletion_revision: 0))
      refute Repo.exists?(eligible)
    end

    test "仅 Analysis 检查点缺失可唤醒，修复后或失败退避期内不唤醒", %{now: now} do
      {_, article, _, _} = mock_article(:post)

      progress =
        Repo.insert!(%InteractionProgress{
          article_id: article.id,
          type: "upvote",
          emotion: "fixed"
        })

      eligible = from(p in Analysis.interaction_repair_query(), where: p.id == ^progress.id)
      assert Repo.exists?(eligible)
      assert "analysis" in ready(@before_queue)
      progress = Repo.update!(Ecto.Changeset.change(progress, failure_reason: "retry"))
      refute Repo.exists?(eligible)

      progress =
        Repo.update!(Ecto.Changeset.change(progress, updated_at: DateTime.add(now, -10, :second)))

      assert Repo.exists?(eligible)
      Repo.update!(Ecto.Changeset.change(progress, published_until: now))
      refute Repo.exists?(eligible)
    end

    for role <- ~w(search cache ticket_repair) do
      test "单独到期的 #{role} 只唤醒自身" do
        now = @before_queue
        expires = DateTime.add(now, 1, :second)
        progress = insert_progress(unquote(role), expires)
        assert ready_publications(now) == []
        assert ready_publications(expires) == [unquote(role)]
        Repo.update!(Ecto.Changeset.change(progress, applied: progress.requested))
        assert ready_publications(expires) == []
      end
    end

    test "活跃 Job 只屏蔽对应角色，全部已调度时不重复唤醒", %{now: now} do
      {_, article, _, actor} = mock_article(:post)
      assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
      event = Repo.get_by!(InteractionEvent, article_ref: article.id)
      assert {:ok, _} = InteractionDispatcher.dispatch()

      Repo.update!(Ecto.Changeset.change(Repo.reload!(event), wakeup_pending: true))

      for role <- ~w(search cache ticket_repair), do: insert_progress(role, now)
      now = DateTime.utc_now(:second)

      roles =
        ~w(dispatch stats preview analysis ticket achievement notification search cache ticket_repair)

      assert Enum.sort(ready(now)) == Enum.sort(roles)

      jobs =
        for role <- roles, into: %{} do
          {:ok, job} =
            if role == "dispatch" do
              Jobs.interaction_dispatch()
            else
              Jobs.interaction_consume(String.to_existing_atom(role))
            end

          refute role in ready(now)
          {role, job}
        end

      assert ready(now) == []

      assert Enum.sort(Repo.all(InteractionDispatcher.poll_query(now))) ==
               Enum.sort(Enum.map(roles, &{&1, "scheduled"}))

      Repo.update!(Ecto.Changeset.change(jobs["cache"], state: "completed"))
      assert ready(now) == ["cache"]
    end
  end

  defp insert_progress(role, now) do
    Repo.insert!(%ConsumerProgress{
      consumer: role,
      target_type: "article",
      target_ref: Ecto.UUID.generate(),
      type: "upvote",
      emotion: "fixed",
      scope_ref: "stable",
      requested: 1,
      oldest_pending_at: now,
      available_at: now
    })
  end

  defp record_query(_, _, _, owner) do
    if self() == owner, do: send(owner, :query)
  end

  defp ready_publications(now) do
    Enum.filter(ready(now), &(&1 in ~w(preview search cache ticket_repair)))
  end

  defp ready(now) do
    for {role, "ready"} <- Repo.all(InteractionDispatcher.poll_query(now)), do: role
  end
end
