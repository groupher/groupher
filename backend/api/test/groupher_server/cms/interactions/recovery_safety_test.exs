defmodule GroupherServer.Test.CMS.Interactions.RecoverySafetyTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{Accounts, Analysis, CMS, Messaging, Passport, Repo}
  alias Accounts.Model.Achievement
  alias CMS.Interactions.{Consumers.Effects, MemberPreviews}

  alias CMS.Interactions.Model.{
    ConsumerProgress,
    ConsumerRetry,
    ConsumerTodo,
    InteractionEvent,
    NoticeOrigin
  }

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
                 from(r in ConsumerRetry, where: r.work_type == "todo" and r.work_id == ^todo.id),
                 :count
               )

      assert %{type: @operation, actor_id: actor_id, recipient_id: recipient_id} =
               Repo.get!(NoticeOrigin, event.fact_ref)

      assert actor_id == ctx.actor.id and recipient_id == ctx.author.id
      assert [%{withdrawn_at: nil}] = notice_facts(ctx.author.id, [event.fact_ref])

      assert {:ok, %{entries: [%{actor_count: 1}]}} =
               Messaging.inbox_page(ctx.author.id, :notification, 10, nil)

      assert {:ok, %{unread_total_count: 1}} = Messaging.inbox_summary(ctx.author.id)

      refute Repo.get_by(Notice,
               article_id: ctx.article.id,
               user_id: ctx.author.id,
               type: @operation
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
    assert [] = notice_facts(ctx.author.id, [event.fact_ref])
    assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.author.id, :notification, 10, nil)
    refute Repo.get_by(Notice, article_id: ctx.article.id, user_id: ctx.author.id, type: :upvote)
  end

  test "身份脱离后旧 actor 不能再写互动，集合和已发布头像不复活", ctx do
    actor = ctx.actor
    assert {:ok, _} = CMS.Interactions.upvote(ctx.article, actor, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.emotion(ctx.article, :heart, actor, Ecto.UUID.generate())

    assert {:ok, folder} = Accounts.create_collect_folder(%{title: "Detached collection"}, actor)

    assert {:ok, _} =
             Accounts.add_article_to_collect_folder(
               ctx.article,
               folder.id,
               actor,
               Ecto.UUID.generate()
             )

    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, _} = CMS.Interactions.Projection.AsyncStats.run()
    assert {:ok, _} = MemberPreviews.run()
    assert {:ok, _} = Effects.run(:notification)
    assert {:ok, _} = Effects.run(:achievement)
    assert %{articles_collects_count: 1} = Repo.get_by!(Achievement, user_id: ctx.author.id)
    origins = Repo.all(from(o in NoticeOrigin, where: o.article_ref == ^ctx.article.id))
    assert Enum.sort(Enum.map(origins, & &1.type)) == [:collect, :upvote]
    refs = Enum.map(origins, & &1.fact_ref)
    assert [%{withdrawn_at: nil}, %{withdrawn_at: nil}] = notice_facts(ctx.author.id, refs)
    assert {:ok, %{unread_total_count: 2}} = Messaging.inbox_summary(ctx.author.id)

    assert %{latest_users: [%{user_id: actor_id}]} =
             CMS.Interactions.Projection.AsyncRead.member_preview(
               "article",
               "upvote",
               "fixed",
               ctx.article.id
             )

    assert actor_id == actor.id

    assert {:error, :rollback_probe} =
             Repo.transact_result(fn ->
               assert {:ok, :pass} = Accounts.retire_interaction_identity(actor.id)
               {:error, :rollback_probe}
             end)

    assert is_nil(Repo.get!(Accounts.Model.User, actor.id).interaction_detached_at)
    assert Repo.get(Accounts.Model.CollectFolder, folder.id)
    assert [%{withdrawn_at: nil}, %{withdrawn_at: nil}] = notice_facts(ctx.author.id, refs)

    assert {:ok, :pass} = Accounts.retire_interaction_identity(actor.id)
    assert {:ok, :pass} = Accounts.retire_interaction_identity(actor.id)
    assert Repo.get!(Accounts.Model.User, actor.id).interaction_detached_at

    for ref <- refs do
      assert %{actor_id: nil, recipient_id: nil, erased_at: erased} = Repo.get!(NoticeOrigin, ref)
      assert erased
    end

    assert [%{withdrawn_at: first}, %{withdrawn_at: second}] = notice_facts(ctx.author.id, refs)
    assert first
    assert second
    assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.author.id, :notification, 10, nil)
    assert {:ok, %{unread_total_count: 0}} = Messaging.inbox_summary(ctx.author.id)
    refute Repo.get_by(Notice, article_id: ctx.article.id, user_id: ctx.author.id, type: :upvote)
    assert %{articles_collects_count: 0} = Repo.get_by!(Achievement, user_id: ctx.author.id)
    refute Repo.get(Accounts.Model.CollectFolder, folder.id)

    refute Repo.exists?(
             from(e in Accounts.Model.CollectFolderEntry, where: e.folder_id == ^folder.id)
           )

    assert %{latest_users: []} =
             CMS.Interactions.Projection.AsyncRead.member_preview(
               "article",
               "upvote",
               "fixed",
               ctx.article.id
             )

    assert {:error, _} = CMS.Interactions.upvote(ctx.article, actor, Ecto.UUID.generate())

    assert {:error, _} =
             CMS.Interactions.emotion(ctx.article, :heart, actor, Ecto.UUID.generate())

    assert {:error, _} = CMS.Interactions.collect(ctx.article, actor, Ecto.UUID.generate())

    assert {:error, _} =
             CMS.Comments.create_comment(
               :post,
               ctx.article,
               mock_comment(),
               actor,
               Ecto.UUID.generate()
             )

    assert {:ok, _} = CMS.Interactions.Projection.AsyncStats.run()
    assert {:ok, _} = MemberPreviews.run()

    assert %{upvotes_count: 0, collects_count: 0, viewer_has_upvoted: false} =
             CMS.Interactions.viewer_state(ctx.article, actor)

    refute Repo.exists?(from(e in InteractionEvent, where: e.identity_ref == ^actor.id))
  end

  test "已脱离成员不取消同批其他成员的通知", ctx do
    {:ok, other} = db_insert(:user)
    assert {:ok, _} = CMS.Interactions.upvote(ctx.article, ctx.actor, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.upvote(ctx.article, other, Ecto.UUID.generate())

    detached =
      Repo.get_by!(InteractionEvent, article_ref: ctx.article.id, identity_ref: ctx.actor.id)

    remaining =
      Repo.get_by!(InteractionEvent, article_ref: ctx.article.id, identity_ref: other.id)

    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, :pass} = Accounts.retire_interaction_identity(ctx.actor.id)
    assert {:ok, _} = Effects.run(:notification)

    assert [%{occurrence_ref: ref, withdrawn_at: nil}] =
             notice_facts(ctx.author.id, [detached.fact_ref, remaining.fact_ref])

    assert ref == remaining.fact_ref
    assert %{actor_id: actor_id, recipient_id: recipient_id} = Repo.get!(NoticeOrigin, ref)
    assert actor_id == other.id and recipient_id == ctx.author.id

    assert {:ok, %{entries: [%{actor_count: 1}]}} =
             Messaging.inbox_page(ctx.author.id, :notification, 10, nil)

    assert {:ok, %{unread_total_count: 1}} = Messaging.inbox_summary(ctx.author.id)
    refute Repo.get_by(Notice, article_id: ctx.article.id, user_id: ctx.author.id, type: :upvote)
  end

  test "脱离的作者不会经后来互动重新登记通知和成就身份", ctx do
    assert {:ok, :pass} = Accounts.retire_interaction_identity(ctx.author.id)
    assert {:ok, _} = CMS.Interactions.upvote(ctx.article, ctx.actor, Ecto.UUID.generate())
    event = Repo.get_by!(InteractionEvent, article_ref: ctx.article.id)
    assert is_nil(event.author_user_ref)
    assert event.identity_ref == ctx.actor.id
    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, _} = Effects.run(:notification)
    assert {:ok, _} = Effects.run(:achievement)
    refute Repo.get_by(Notice, article_id: ctx.article.id, user_id: ctx.author.id, type: :upvote)
  end

  test "已移除的请求绑定不会改变原始作者成就或重新投递通知", ctx do
    {:ok, mirror} = mock_community(ctx.author)

    assert {:ok, _} =
             Repo.transact(fn ->
               CMS.Articles.BindingPersist.mirror(ctx.article, mirror, Ecto.UUID.generate())
             end)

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
             Repo.transact(fn ->
               CMS.Articles.BindingPersist.unmirror(ctx.article, mirror, Ecto.UUID.generate())
             end)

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
    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 1

    add = Repo.get_by!(InteractionEvent, article_ref: ctx.article.id, action: :add)
    failed = fail_todo("notification", add.id)

    assert {:ok, _} = CMS.Interactions.undo_upvote(ctx.article, ctx.actor, Ecto.UUID.generate())
    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 1

    remove = Repo.get_by!(InteractionEvent, fact_ref: add.fact_ref, action: :remove)
    assert :ok = GroupherServer.Test.InteractionCacheFixture.configure!()
    assert {:ok, _} = CMS.Interactions.Projection.AsyncStats.publish([ctx.article.id])

    # Other tests may leave eligible work in this database. Run bounded batches
    # until the fixture's own requested generations and exact todos have settled.
    for _ <- 1..4 do
      assert {:ok, _} = MemberPreviews.run()

      for role <- [
            :analysis,
            :ticket_repair,
            :ticket,
            :achievement,
            :search,
            :cache,
            :notification
          ],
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

    assert %{status: :failed} = Repo.get!(ConsumerTodo, failed.id)
    assert [%{withdrawn_at: withdrawn} = tombstone] = notice_facts(ctx.author.id, [add.fact_ref])
    assert withdrawn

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
    assert %{status: :pending} = Repo.get!(ConsumerTodo, failed.id)
    assert Repo.get!(InteractionEvent, add.id)
    assert [^tombstone] = notice_facts(ctx.author.id, [add.fact_ref])
    assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.author.id, :notification, 10, nil)
  end

  defp notice_facts(recipient, refs) do
    Repo.all(
      from(n in "notice_facts",
        where:
          n.recipient_id == ^recipient and n.occurrence_type == "interaction" and
            n.occurrence_ref in ^refs,
        order_by: n.id,
        select: map(n, [:id, :occurrence_ref, :withdrawn_at])
      ),
      prefix: "messaging"
    )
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

  defp react(:upvote, article, actor) do
    CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
  end

  defp react(:collect, article, actor) do
    CMS.Interactions.collect(article, actor, Ecto.UUID.generate())
  end

  defp react(:emotion, article, actor) do
    CMS.Interactions.emotion(article, :heart, actor, Ecto.UUID.generate())
  end
end
