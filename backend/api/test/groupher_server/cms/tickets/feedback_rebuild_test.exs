defmodule GroupherServer.Test.CMS.Tickets.FeedbackRebuildTest do
  use GroupherServer.TestMate
  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Jobs, Monitor, Repo, Test}
  alias Test.PostUpvoteFixture
  alias CMS.Tickets.{InteractionIntents, FeedbackProjection, FeedbackRebuild}
  alias CMS.Tickets.Model.{InteractionIntent, FeedbackSummary}

  setup do
    {community, post, _, actor} = mock_article(:post)

    {:ok, _} =
      GroupherServer.Test.PassportFixture.grant_community(
        actor,
        community.slug,
        Map.new(~w(ticket.create ticket.read_internal ticket.manage_visibility), &{&1, true})
      )

    {:ok, draft} =
      CMS.Tickets.create_from_post(
        community,
        post.id,
        %{title: "Repair test", digest: "source feedback"},
        actor,
        Ecto.UUID.generate()
      )

    {:ok, internal} = CMS.Tickets.internal_ticket(community, draft.id, actor)

    {:ok, _} =
      CMS.Tickets.publish(
        community,
        internal.id,
        "Reviewed",
        internal.working_copy_revision,
        internal.lifecycle_version,
        internal.workflow_version,
        actor,
        Ecto.UUID.generate(),
        CMS.Tickets.Publication.preview_anchor(community, internal.id)
      )

    {:ok, _} = CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())
    PostUpvoteFixture.project!(post)
    %{community: community, post: post, actor: actor, ticket: internal.id}
  end

  test "异常反馈任务通过 Monitor 保存失败事件并保留重试结果", ctx do
    job = %Oban.Job{
      id: 43,
      args: %{"community_id" => ctx.community.id, "change_id" => "invalid-id"},
      attempt: 1,
      max_attempts: 8
    }

    assert {:error, reason} = Jobs.TicketFeedback.perform(job)
    assert is_binary(reason)

    assert %{
             event: "ticket_projection.failed",
             error_code: "projection_failed",
             outcome: "failed"
           } =
             Repo.get_by!(Monitor.Logs.Model.Event,
               community_id: ctx.community.id,
               job_id: job.id,
               attempt: job.attempt
             )
  end

  test "诊断返回 changeset 错误时记录安全 warning 并继续原失败", ctx do
    import ExUnit.CaptureLog

    output =
      capture_log(fn ->
        assert {:error, reason} =
                 GroupherServer.Jobs.TicketFeedback.perform(%Oban.Job{
                   id: 42,
                   args: %{"community_id" => ctx.community.id, "change_id" => "private-value"},
                   attempt: 0,
                   max_attempts: 8
                 })

        assert is_binary(reason)
      end)

    assert output =~ "Ticket feedback log could not be persisted reason_type=Ecto.Changeset"
    refute output =~ "private-value"
  end

  test "数据库异常且诊断写入也失败时仍进入终态 marker 的 snooze", ctx do
    caller = self()
    ref = make_ref()
    :ok = Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)

    try do
      {pid, monitor} =
        spawn_monitor(fn ->
          result =
            GroupherServer.Jobs.TicketFeedback.perform(%Oban.Job{
              id: 42,
              args: %{"community_id" => ctx.community.id, "change_id" => -1},
              attempt: 8,
              max_attempts: 8
            })

          send(caller, {ref, result})
        end)

      assert_receive {^ref, {:snooze, 30}}, 5000
      assert_receive {:DOWN, ^monitor, :process, ^pid, :normal}
    after
      Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})
    end
  end

  test "确认事务的关联写入失败后保留意图，修复后由下一次尝试消费", ctx do
    alias Jobs.TicketFeedback
    alias Monitor.Logs.Model.Event

    assert {:ok, _} = FeedbackRebuild.run(ctx.community, [], fn _ -> :pass end)

    assert {:ok, :pass} =
             InteractionIntents.enqueue(ctx.community.id, ctx.post.id, ctx.actor.id, [ctx.ticket])

    intent =
      Repo.get_by!(InteractionIntent, community_id: ctx.community.id, post_id: ctx.post.id)

    invalid_intent = Repo.update!(Ecto.Changeset.change(intent, ticket_ids: [nil]))

    job = %Oban.Job{
      id: 42,
      args: %{"community_id" => ctx.community.id, "change_id" => intent.id},
      attempt: 1,
      max_attempts: 8
    }

    assert {:error, _} = TicketFeedback.perform(job)
    assert Repo.get!(InteractionIntent, intent.id)
    refute Repo.get_by(Event, community_id: ctx.community.id, job_id: job.id, attempt: 1)

    Repo.update!(Ecto.Changeset.change(invalid_intent, ticket_ids: [ctx.ticket]))

    assert {:ok, :pass} = TicketFeedback.perform(%{job | attempt: 2})
    refute Repo.get(InteractionIntent, intent.id)

    assert Repo.get_by!(Event,
             community_id: ctx.community.id,
             job_id: job.id,
             attempt: 2,
             phase: "published"
           )
  end

  test "Receipt 已清理的延迟点赞仍保存 outbox 发起人", ctx do
    {:ok, actor} = db_insert(:user)
    command = Ecto.UUID.generate()
    assert {:ok, _} = CMS.Interactions.upvote(ctx.post, actor, command)
    receipt = Repo.get_by!(CMS.Model.CommandReceipt, command_id: command)
    Repo.delete_all(from(r in CMS.Model.CommandReceipt, where: r.id == ^receipt.id))
    PostUpvoteFixture.project!(ctx.post)

    input =
      Repo.one!(
        from(i in InteractionIntent,
          where: i.operation_ref == ^receipt.operation_ref and i.user_id == ^actor.id
        )
      )

    assert input.initiator_key == Integer.to_string(actor.id)
  end

  test "重复扫描已一致且没有待办的来源不新增 rebuild 事件", ctx do
    run = fn -> FeedbackRebuild.run(ctx.community, [], fn _ -> :pass end) end
    assert {:ok, _} = run.()

    events =
      from(e in Monitor.Logs.Model.Event,
        where: e.community_id == ^ctx.community.id and e.phase == "rebuilt"
      )

    before = Repo.aggregate(events, :count, :event_id)
    assert before > 0
    assert {:ok, %{source_differences: 0, ticket_differences: 0, board_differences: 0}} = run.()
    assert Repo.aggregate(events, :count, :event_id) == before
  end

  test "dry run preserves queued evidence; apply repairs counts, clears only covered intents and resumes",
       ctx do
    c = ctx.community
    scope = FeedbackProjection.post(ctx.post.id)
    queue = from(ch in InteractionIntent, where: ch.community_id == ^c.id)
    assert Repo.exists?(queue)
    checkpoint = fn data -> send(self(), {:checkpoint, data.after}) end

    assert {:ok, %{sources: 1, source_differences: 1}} =
             FeedbackRebuild.run(c, [dry_run: true, batch_size: 1], checkpoint)

    assert Repo.exists?(queue)
    assert {:ok, _} = FeedbackRebuild.run(c, [batch_size: 1], checkpoint)
    refute Repo.exists?(queue)

    assert Repo.exists?(
             from(e in Monitor.Logs.Model.Event,
               join: i in Monitor.Logs.Model.Input,
               on: i.event_id == e.event_id,
               where:
                 e.community_id == ^c.id and e.phase == "rebuilt" and i.ticket_id == ^ctx.ticket
             )
           )

    assert_received {:checkpoint, last}

    assert {:ok, %{sources: 0, ticket_differences: 0, board_differences: 0}} =
             FeedbackRebuild.run(c, [dry_run: true, after: last], checkpoint)

    rebuilt_events =
      from(e in Monitor.Logs.Model.Event,
        where: e.community_id == ^c.id and e.phase == "rebuilt"
      )

    before_repair = Repo.aggregate(rebuilt_events, :count, :event_id)

    Repo.update_all(
      from(s in FeedbackSummary, where: s.community_id == ^c.id and s.scope == ^scope),
      set: [participants_count: 17]
    )

    assert {:ok, %{source_differences: 1}} = FeedbackRebuild.run(c, [dry_run: true], checkpoint)
    assert {:ok, %{source_differences: 1}} = FeedbackRebuild.run(c, [], checkpoint)
    assert Repo.aggregate(rebuilt_events, :count, :event_id) > before_repair

    assert {:ok, %{source_differences: 0, ticket_differences: 0, board_differences: 0}} =
             FeedbackRebuild.run(c, [dry_run: true], checkpoint)
  end

  test "an incorrect contribution count and swapped preview identity both register as drift",
       ctx do
    {:ok, _} = CMS.Interactions.upvote(ctx.post, elem(db_insert(:user), 1), Ecto.UUID.generate())
    run = fn opts -> FeedbackRebuild.run(ctx.community, opts, fn _ -> :pass end) end
    assert {:ok, _} = run.([])
    ticket = FeedbackProjection.ticket(ctx.ticket)

    Repo.update_all(
      from(m in FeedbackSummary,
        where: m.community_id == ^ctx.community.id and m.scope == ^ticket
      ),
      set: [participants_count: 7]
    )

    Repo.query!(
      "UPDATE cms.ticket_feedback_summaries SET preview_users = ARRAY[preview_users[2],preview_users[1]] WHERE community_id=$1 AND scope='board'",
      [ctx.community.id]
    )

    assert {:ok, %{source_differences: 0, ticket_differences: 1, board_differences: 1}} =
             run.(dry_run: true)

    assert {:ok, _} = run.([])

    assert {:ok, %{source_differences: 0, ticket_differences: 0, board_differences: 0}} =
             run.(dry_run: true)
  end

  test "repair detects a wrong bitmap identity even when the headcount matches", ctx do
    run = fn opts -> FeedbackRebuild.run(ctx.community, opts, fn _ -> :pass end) end
    assert {:ok, _} = run.([])
    scope = FeedbackProjection.ticket(ctx.ticket)
    {:ok, other} = db_insert(:user)

    from(s in FeedbackSummary,
      where: s.community_id == ^ctx.community.id and s.scope == ^scope,
      update: [set: [interaction_user_ids: fragment("rb64_build(?::bigint[])", ^[other.id])]]
    )
    |> Repo.update_all([])

    assert {:ok, %{ticket_differences: 1}} = run.(dry_run: true)
    assert {:ok, %{ticket_differences: 1}} = run.([])
    assert {:ok, %{ticket_differences: 0}} = run.(dry_run: true)
  end

  test "profile projection job updates the stored preview without changing membership", ctx do
    assert {:ok, _} = FeedbackRebuild.run(ctx.community, [], fn _ -> :ok end)
    scope = FeedbackProjection.ticket(ctx.ticket)
    read = fn -> Repo.get_by!(FeedbackSummary, community_id: ctx.community.id, scope: scope) end
    before = read.()

    assert {:ok, _} =
             Accounts.Profiles.update_profile(ctx.actor, %{
               nickname: "Updated participant",
               avatar: "/updated.png"
             })

    assert read.().preview_users == before.preview_users

    actor_id = ctx.actor.id

    job =
      Repo.one!(
        from(job in Oban.Job,
          where: job.worker == "GroupherServer.Jobs.ProfileProjection",
          where: job.args["user_id"] == ^actor_id,
          where: job.args["projection"] == "ticket_feedback"
        )
      )

    assert {:ok, _} = GroupherServer.Jobs.ProfileProjection.perform(job)

    after_profile = read.()
    assert after_profile.membership_revision == before.membership_revision
    assert after_profile.participants_count == 1

    assert [%{nickname: "Updated participant", avatar: "/updated.png"}] =
             after_profile.preview_users
  end

  test "a final failed wakeup covers distinct Ticket intents and a later write wakes the source",
       ctx do
    c = ctx.community
    assert {:ok, _} = FeedbackRebuild.run(c, [], fn _ -> :pass end)
    other = Ecto.UUID.generate()
    assert {:ok, :pass} = InteractionIntents.enqueue(c.id, ctx.post.id, nil, [ctx.ticket])
    assert {:ok, :pass} = InteractionIntents.enqueue(c.id, ctx.post.id, nil, [other])

    query =
      from(ch in InteractionIntent,
        where: ch.community_id == ^c.id and ch.post_id == ^ctx.post.id
      )

    id = Repo.one!(select(query, [ch], min(ch.id)))
    non_owner = Repo.one!(select(query, [ch], max(ch.id)))
    assert non_owner > id
    assert {:ok, 0} = InteractionIntents.failed(non_owner)
    refute Repo.exists?(where(query, [ch], ch.failed))
    assert {:ok, 2} = InteractionIntents.failed(id)
    assert {:ok, 0} = InteractionIntents.failed(id)
    refute Repo.exists?(where(query, [ch], not ch.failed))
    assert {:ok, %{participation: %{state: :unavailable}}} = CMS.Tickets.board_feedback(c)

    assert {:ok, :pass} =
             InteractionIntents.enqueue(c.id, ctx.post.id, ctx.actor.id, [ctx.ticket])

    [[new]] =
      Repo.query!(
        "SELECT change_id FROM cms.ticket_feedback_wakeups WHERE community_id=$1 AND post_id=$2",
        [c.id, Ecto.UUID.dump!(ctx.post.id)]
      ).rows

    assert new > id
    assert {:ok, :pass} = InteractionIntents.consume(c.id, new)
    refute Repo.exists?(query)
    assert {:ok, %{participation: %{state: :ready}}} = CMS.Tickets.board_feedback(c)
  end

  test "the final attempt keeps its wakeup when persisting failure also fails", ctx do
    community_id = ctx.community.id
    assert {:ok, :pass} = InteractionIntents.enqueue(community_id, ctx.post.id, nil, [ctx.ticket])

    [[id]] =
      Repo.query!(
        "SELECT change_id FROM cms.ticket_feedback_wakeups WHERE community_id=$1 AND post_id=$2",
        [community_id, Ecto.UUID.dump!(ctx.post.id)]
      ).rows

    Repo.query!("""
    CREATE FUNCTION pg_temp.reject_feedback_wakeup_delete() RETURNS trigger
    LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'feedback wakeup temporarily unavailable'; END; $$
    """)

    Repo.query!("""
    CREATE TRIGGER reject_feedback_wakeup_delete
    BEFORE DELETE ON cms.ticket_feedback_wakeups
    FOR EACH ROW WHEN (OLD.change_id = #{id})
    EXECUTE FUNCTION pg_temp.reject_feedback_wakeup_delete()
    """)

    job = %Oban.Job{
      args: %{"community_id" => community_id, "change_id" => id},
      attempt: 8,
      max_attempts: 8
    }

    assert {:snooze, 30} = GroupherServer.Jobs.TicketFeedback.perform(job)
    refute Repo.get!(InteractionIntent, id).failed

    failure =
      Repo.one!(
        from(e in Monitor.Logs.Model.Event,
          join: i in Monitor.Logs.Model.Input,
          on: i.event_id == e.event_id,
          where: i.change_id == ^id and e.phase == "failed",
          distinct: true,
          select: e
        )
      )

    assert failure.level == "error"
    assert failure.attempt == 8

    Repo.query!("DROP TRIGGER reject_feedback_wakeup_delete ON cms.ticket_feedback_wakeups")
    assert {:ok, :pass} = GroupherServer.Jobs.TicketFeedback.perform(job)
    refute Repo.get(InteractionIntent, id)
  end

  test "a discarded intent hides old participation until successful recovery", ctx do
    c = ctx.community
    assert {:ok, _} = FeedbackRebuild.run(c, [], fn _ -> :ok end)

    assert {:ok, :pass} =
             InteractionIntents.source_changed(
               Repo.get!(CMS.Model.Article, ctx.post.id),
               ctx.actor.id
             )

    id = Repo.one!(from(ch in InteractionIntent, where: ch.community_id == ^c.id, select: ch.id))
    assert {:ok, 1} = InteractionIntents.failed(id)

    assert {:ok,
            %{participation: %{state: :unavailable, participants_count: nil, preview_users: nil}}} =
             CMS.Tickets.board_feedback(c)

    assert {:ok, :pass} = InteractionIntents.consume(c.id, id)

    assert {:ok, %{participation: %{state: :ready, participants_count: 1}}} =
             CMS.Tickets.board_feedback(c)
  end
end
