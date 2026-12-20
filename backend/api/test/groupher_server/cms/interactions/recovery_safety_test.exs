defmodule GroupherServer.Test.CMS.Interactions.RecoverySafetyTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{Accounts, Analysis, CMS, Messaging, Passport, Repo}
  alias Accounts.Model.Achievement
  alias CMS.Interactions.{Consumers.Effects, MemberPreviews}
  alias CMS.Interactions.Model.{ConsumerProgress, ConsumerRetry, ConsumerTodo, InteractionEvent}
  alias CMS.Outbox.{InteractionDispatcher, InteractionProgress, InteractionQueue}
  alias Passport.Model.GlobalPassport
  alias Messaging.Model.Notice

  setup do
    {community, article, _, author} = mock_article(:post)
    {:ok, actor} = db_insert(:user)
    {:ok, root} = db_insert(:user)
    Repo.insert!(GlobalPassport.changeset(%GlobalPassport{}, %{user_id: root.id, is_root: true}))
    %{community: community, article: article, author: author, actor: actor, root: root}
  end

  for operation <- [:upvote, :collect] do
    @operation operation
    test "#{operation} 精确人工重投需管理员、失败代次和原因，单项确认幂等", ctx do
      assert {:ok, _} = react(@operation, ctx.article, ctx.actor)
      assert {:ok, count} = InteractionDispatcher.dispatch()
      assert count >= 1
      event = Repo.get_by!(InteractionEvent, article_ref: ctx.article.id)
      todo = fail_todo("notification", event.id)

      assert {:error, :permission_denied} =
               CMS.retry_interaction_work(:todo, todo.id, todo.generation, ctx.actor, "probe")

      assert {:error, :interaction_retry_reason_required} =
               CMS.retry_interaction_work(:todo, todo.id, todo.generation, ctx.root, " ")

      assert {:error, :stale_interaction_claim} =
               CMS.retry_interaction_work(:todo, todo.id, todo.generation + 1, ctx.root, "probe")

      assert {:ok, %{outcome: :requeued, retry: retry}} =
               CMS.retry_interaction_work(
                 :todo,
                 todo.id,
                 todo.generation,
                 ctx.root,
                 "Checked current source"
               )

      assert retry.actor_ref == ctx.root.id
      assert retry.generation == todo.generation
      assert retry.consumer == "notification"
      assert retry.target_ref == ctx.article.id

      assert {:ok, %{outcome: :already_retried, retry: ^retry}} =
               CMS.retry_interaction_work(
                 :todo,
                 todo.id,
                 todo.generation,
                 ctx.root,
                 "Repeated request"
               )

      assert {:ok, _} = Effects.run(:notification)
      assert %{status: :done} = Repo.get!(ConsumerTodo, todo.id)
      assert {:ok, _} = Effects.run(:notification)

      assert 1 ==
               Repo.aggregate(
                 from(r in ConsumerRetry, where: r.work_kind == "todo" and r.work_id == ^todo.id),
                 :count
               )

      type = if @operation == :collect, do: :collect, else: :upvote

      assert %{from_users_count: 1} =
               Repo.get_by!(Notice,
                 article_id: ctx.article.id,
                 user_id: ctx.author.id,
                 type: type
               )
    end
  end

  test "Article 表情统计单项重投后按当前 Fact 发布", ctx do
    assert {:ok, _} = react(:emotion, ctx.article, ctx.actor)
    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 1
    event = Repo.get_by!(InteractionEvent, article_ref: ctx.article.id)
    todo = fail_todo("stats", event.id)

    assert {:ok, %{outcome: :requeued}} =
             CMS.retry_interaction_work(
               :todo,
               todo.id,
               todo.generation,
               ctx.root,
               "Repair emotion"
             )

    assert {:ok, _} = CMS.Interactions.Projection.AsyncStats.run()
    assert %{status: :done} = Repo.get!(ConsumerTodo, todo.id)
    state = CMS.Interactions.public_state(ctx.article)
    assert %{count: 1} = Enum.find(state.emotions, &(&1.emotion == :heart))
  end

  test "合并进度重投保留后来请求，失效的旧领取不能确认", ctx do
    assert {:ok, _} = CMS.Interactions.upvote(ctx.article, ctx.actor, Ecto.UUID.generate())
    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 1
    assert {:ok, claims} = InteractionProgress.claim("preview")
    claim = Enum.find(claims, &(&1.target_ref == ctx.article.id))
    assert claim

    Repo.update!(
      Ecto.Changeset.change(claim,
        status: :failed,
        failure_generation: 8,
        attempts: 8,
        lease_until: nil
      )
    )

    assert {:ok, _} = CMS.Interactions.undo_upvote(ctx.article, ctx.actor, Ecto.UUID.generate())
    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 1

    assert {:ok, %{outcome: :requeued}} =
             CMS.retry_interaction_work(:progress, claim.id, 8, ctx.root, "Repair preview")

    assert {:ok, [:published]} = MemberPreviews.run()
    assert %{requested: 2, applied: 2} = Repo.get!(ConsumerProgress, claim.id)
    assert {:error, _} = Repo.transact_result(fn -> InteractionProgress.lock(claim) end)
  end

  test "已脱离的发起人不能通过重投恢复通知身份", ctx do
    assert {:ok, _} = CMS.Interactions.upvote(ctx.article, ctx.actor, Ecto.UUID.generate())
    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 1
    event = Repo.get_by!(InteractionEvent, article_ref: ctx.article.id)
    todo = fail_todo("notification", event.id)
    assert {:ok, :pass} = Analysis.Participation.detach_account(ctx.actor.id)

    assert {:ok, %{outcome: :requeued}} =
             CMS.retry_interaction_work(
               :todo,
               todo.id,
               todo.generation,
               ctx.root,
               "Check erased source"
             )

    assert {:ok, _} = Effects.run(:notification)
    assert %{status: :terminated} = Repo.get!(ConsumerTodo, todo.id)
    refute Repo.get_by(Notice, article_id: ctx.article.id, user_id: ctx.author.id, type: :upvote)
  end

  test "已移除的请求绑定不会改变原始作者成就或重新投递通知", ctx do
    {:ok, mirror} = mock_community(ctx.author)

    assert {:ok, _} =
             Repo.transact(fn -> CMS.Articles.BindingPersist.mirror(ctx.article, mirror) end)

    assert {:ok, _} =
             CMS.Interactions.upvote(
               Map.put(ctx.article, :community, mirror),
               ctx.actor,
               Ecto.UUID.generate()
             )

    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 1
    event = Repo.get_by!(InteractionEvent, article_ref: ctx.article.id)
    achievement = fail_todo("achievement", event.id)
    notification = fail_todo("notification", event.id)

    assert {:ok, :done} =
             Repo.transact(fn -> CMS.Articles.BindingPersist.unmirror(ctx.article, mirror) end)

    assert {:ok, %{outcome: :requeued}} =
             CMS.retry_interaction_work(
               :todo,
               achievement.id,
               achievement.generation,
               ctx.root,
               "Frozen author"
             )

    assert {:ok, %{outcome: :requeued}} =
             CMS.retry_interaction_work(
               :todo,
               notification.id,
               notification.generation,
               ctx.root,
               "Removed binding"
             )

    assert {:ok, _} = Effects.run(:achievement)
    assert {:ok, _} = Effects.run(:notification)
    assert %{articles_upvotes_count: 1} = Repo.get_by!(Achievement, user_id: ctx.author.id)
    assert %{status: :terminated} = Repo.get!(ConsumerTodo, notification.id)
  end

  test "保留期清理仅释放已完成来源，失败重投与关联数据保持完整", ctx do
    assert {:ok, _} = CMS.Interactions.upvote(ctx.article, ctx.actor, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.undo_upvote(ctx.article, ctx.actor, Ecto.UUID.generate())
    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 2
    events = Repo.all(from(e in InteractionEvent, where: e.article_ref == ^ctx.article.id))
    add = Enum.find(events, &(&1.action == :add))
    remove = Enum.find(events, &(&1.action == :remove))
    failed = fail_todo("notification", add.id)
    assert :ok = GroupherServer.Test.InteractionCacheFixture.configure!()
    assert {:ok, _} = CMS.Interactions.Projection.AsyncStats.publish([ctx.article.id])

    # Other tests may leave eligible work in this database. Run bounded batches
    # until the fixture's own requested generations and exact todos have settled.
    for _ <- 1..4 do
      assert {:ok, _} = MemberPreviews.run()

      for role <- [:analysis, :ticket_repair, :ticket, :achievement, :search, :cache],
          do: assert({:ok, _} = CMS.Interactions.Consumers.run(role))
    end

    refute Repo.exists?(
             from(p in ConsumerProgress,
               where:
                 p.target_ref == ^ctx.article.id and
                   (p.requested > p.applied or p.status in [:claimed, :failed])
             )
           )

    refute Repo.exists?(
             from(t in ConsumerTodo,
               where: t.event_id == ^remove.id and t.status not in [:done, :terminated]
             )
           )

    old = ~U[1970-01-01 00:00:01Z]
    now = ~U[1970-01-01 00:03:00Z]

    Repo.update_all(from(e in InteractionEvent, where: e.id in ^[add.id, remove.id]),
      set: [inserted_at: old]
    )

    Repo.update_all(
      from(r in CMS.Model.CommandReceipt,
        where: r.operation_ref in ^[add.operation_ref, remove.operation_ref]
      ),
      set: [identity_expires_at: old, expires_at: old]
    )

    Repo.update_all(
      from(t in ConsumerTodo,
        where: t.event_id in ^[add.id, remove.id] and t.status in [:done, :terminated]
      ),
      set: [completed_at: old]
    )

    previous = Application.get_env(:groupher_server, :interaction_retention_seconds)
    Application.put_env(:groupher_server, :interaction_retention_seconds, 60)

    on_exit(fn ->
      Application.put_env(:groupher_server, :interaction_retention_seconds, previous)
    end)

    assert {:ok, %{events: 1}} = CMS.prune_interaction_sources(now, 100)
    assert Repo.get!(InteractionEvent, add.id)
    refute Repo.get(InteractionEvent, remove.id)

    assert {:ok, %{outcome: :requeued}} =
             CMS.retry_interaction_work(
               :todo,
               failed.id,
               failed.generation,
               ctx.root,
               "Recover before pruning"
             )

    assert {:ok, %{events: 0}} = CMS.prune_interaction_sources(now, 100)
    assert Repo.get!(ConsumerTodo, failed.id)
    assert Repo.get!(InteractionEvent, add.id)
  end

  defp fail_todo(role, event_id) do
    assert {:ok, claims} = InteractionQueue.claim(role)
    claim = Enum.find(claims, &(&1.event_id == event_id))
    assert claim
    Repo.update!(Ecto.Changeset.change(claim, status: :failed, attempts: 8, lease_until: nil))
  end

  test "保留期清理仅释放已过覆盖版本的凭证，当前版本和仍有来源的凭证保留", ctx do
    alias CMS.Interactions.Model.Publication
    alias CMS.Interactions.Projection.AsyncStats

    assert {:ok, _} = CMS.Interactions.upvote(ctx.article, ctx.actor, Ecto.UUID.generate())
    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, _} = AsyncStats.publish([ctx.article.id])
    assert {:ok, :scheduled} = AsyncStats.repair(ctx.article.id)
    assert {:ok, _} = AsyncStats.run()
    assert {:ok, :scheduled} = AsyncStats.repair(ctx.article.id)
    assert {:ok, _} = AsyncStats.run()

    old = ~U[1970-01-01 00:00:01Z]
    now = ~U[1970-01-01 00:03:00Z]

    Repo.update_all(from(p in Publication, where: p.target_ref == ^ctx.article.id),
      set: [published_at: old]
    )

    previous = Application.get_env(:groupher_server, :interaction_retention_seconds)
    Application.put_env(:groupher_server, :interaction_retention_seconds, 60)

    on_exit(fn ->
      Application.put_env(:groupher_server, :interaction_retention_seconds, previous)
    end)

    assert {:ok, %{publications: count}} = CMS.prune_interaction_sources(now, 100)
    assert count >= 1
    assert Repo.get_by!(Publication, target_ref: ctx.article.id, revision: 1)
    refute Repo.get_by(Publication, target_ref: ctx.article.id, revision: 2)
    assert Repo.get_by!(Publication, target_ref: ctx.article.id, revision: 3)
  end

  defp react(:upvote, article, actor),
    do: CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())

  defp react(:collect, article, actor),
    do: CMS.Interactions.collect(article, actor, Ecto.UUID.generate())

  defp react(:emotion, article, actor),
    do: CMS.Interactions.emotion(article, :heart, actor, Ecto.UUID.generate())
end
