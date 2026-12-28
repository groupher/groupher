defmodule GroupherServer.Test.CMS.Comments.NoticeDeliveryTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  import GroupherServer.Support.Factory

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{CMS, EventHub, Messaging, Passport, Performance, Repo}
  alias CMS.Model.{ArticleBinding, BindingInstance, PostPublication}
  alias CMS.Model.Mentions.Receipt
  alias EventHub.{Model, Runner, WorkItems}
  alias Messaging.NotificationRead
  alias Performance.SqlCapture

  @moduletag :committed
  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"

  setup do
    for key <- [:direct_preferences, :post_comment_joint] do
      previous = Application.fetch_env(:groupher_server, key)
      Application.put_env(:groupher_server, key, true)

      on_exit(fn ->
        case previous do
          {:ok, value} -> Application.put_env(:groupher_server, key, value)
          :error -> Application.delete_env(:groupher_server, key)
        end
      end)
    end

    Sandbox.unboxed_run(Repo, fn ->
      suffix = String.slice(Ecto.UUID.generate(), 0, 12)
      {:ok, owner} = db_insert(:user, login: "owner_" <> suffix)
      {:ok, reader} = db_insert(:user, login: "reader_" <> suffix)
      {:ok, other} = db_insert(:user, login: "other_" <> suffix)

      for user <- [owner, reader, other] do
        assert {:ok, _} =
                 Messaging.update_direct_preferences(user, Ecto.UUID.generate(), %{
                   enabled: true,
                   generation: 0
                 })
      end

      {:ok, site} = mock_community(owner)
      {^site, post, _, _} = mock_article(:post, site, owner)
      binding = Repo.get_by!(ArticleBinding, article_id: post.id, community_id: site.id)

      on_exit(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          events =
            from(e in Model.Event,
              where:
                e.type in ["post_comment_noticed", "post_comment_started", "post_comment_opened"] and
                  fragment("?->>'article_ref' = ?", e.payload, ^post.id)
            )

          pages =
            from(e in Model.Event,
              where:
                e.type == "post_comment_review_page" and
                  fragment("?->>'article_ref' = ?", e.payload, ^post.id)
            )

          ids = Repo.all(from(e in events, select: e.id))
          page_ids = Repo.all(from(e in pages, select: e.id))

          checks =
            from(e in Model.Event,
              where: e.type == "post_comment_notice_rechecked" and e.causation_id in ^ids
            )

          check_ids = Repo.all(from(e in checks, select: e.id))

          Repo.delete_all(
            from(w in Model.WorkItem, where: w.event_id in ^(ids ++ check_ids ++ page_ids))
          )

          Repo.delete_all(
            from(p in Messaging.DirectPreferences.Preference,
              where: p.recipient_id in ^[owner.id, reader.id, other.id]
            )
          )

          Repo.delete_all(pages)
          Repo.delete_all(checks)
          Repo.delete_all(events)
          Repo.delete_all(from(p in PostPublication, where: p.target_ref == ^post.id))

          Repo.delete_all(
            from(b in CMS.Model.ArticleReviewBlock, where: b.article_id == ^post.id)
          )

          assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(site.slug)
          Repo.delete_all(from(i in BindingInstance, where: i.community_ref == ^site.ref))
        end)
      end)

      %{owner: owner, reader: reader, other: other, site: site, post: post, binding: binding}
    end)
  end

  test "普通评论取文章 UUID，作者只收到一份直接依据", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      id = Ecto.UUID.generate()

      {created, sample} =
        SqlCapture.capture("comment", "direct", fn -> create(ctx, ctx.reader, plain(), id) end)

      assert {:ok, comment} = created

      IO.inspect({SqlCapture.counts(sample.queries)["sql-count"], sample.elapsedUs},
        label: "comment direct SQL"
      )

      [event] = events(comment)
      assert event.payload["role"] == "comment"
      assert event.payload["target_ref"] == ctx.post.id
      assert event.payload["recipient_id"] == ctx.owner.id
      assert event.occurred_at == comment.inserted_at

      assert event.operation_ref ==
               Repo.get_by!(CMS.Model.CommandReceipt, command_id: id).operation_ref

      assert {:ok, replay} = create(ctx, ctx.reader, plain(), id)
      assert replay.id == comment.id
      assert [^event] = events(comment)
      assert {:ok, [%{status: :completed}]} = consume(event)
      assert {:ok, %{notification: 1, mention: 0}} = NotificationRead.summary(ctx.owner.id)

      assert {:ok, %{entries: [%{id: display_id, read_ref: ref, activity_type: "comment"}]}} =
               Messaging.inbox_page(ctx.owner.id, :notification, 10, nil)

      assert {:ok, %{url: url}} = Messaging.inbox_detail(ctx.owner.id, to_string(display_id))
      assert url == "/#{ctx.site.slug}/post/#{ctx.post.inner_id}#comment-#{comment.inner_id}"
      assert {:error, _} = Messaging.inbox_detail(ctx.reader.id, to_string(display_id))
      assert {:error, _} = Messaging.confirm_inbox(ctx.reader.id, ref)
      assert {:ok, %{affected_count: 1}} = Messaging.confirm_inbox(ctx.owner.id, ref)
      assert {:ok, %{unread_total_count: 0}} = Messaging.inbox_summary(ctx.owner.id)

      refute Repo.get_by(CMS.Model.CommunitySubscriber,
               user_id: ctx.reader.id,
               community_id: ctx.site.id
             )
    end)
  end

  test "作者即被回复者，重复 @ 同人合并成唯一 Mention", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, parent} = create(ctx, ctx.owner, plain(), Ecto.UUID.generate())
      assert events(parent) == []
      id = Ecto.UUID.generate()

      assert {:ok, reply} =
               CMS.Comments.reply_comment(
                 parent,
                 body([ctx.owner, ctx.owner, ctx.reader]),
                 ctx.reader,
                 id
               )

      [event] = events(reply)
      assert event.payload["role"] == "reply"
      assert event.payload["target_ref"] == parent.id
      assert event.payload["recipient_id"] == ctx.owner.id
      receipt = Repo.get_by!(Receipt, source_ref: Integer.to_string(reply.id))
      assert event.payload["relation_ref"] == receipt.instance_id
      assert event.payload["scope_ref"] == receipt.scope_ref
      assert receipt.occurrence_ref == Integer.to_string(reply.id)
      assert {:ok, [%{status: :completed}]} = consume(event)
      assert {:ok, %{notification: 0, mention: 1}} = NotificationRead.summary(ctx.owner.id)
      assert {:ok, _} = EventHub.handoff(CMS.Comments.NoticeFact.registry!(), event.id, %{})

      assert Repo.aggregate(from(w in Model.WorkItem, where: w.event_id == ^event.id), :count) ==
               1

      assert {:ok, %{notification: 0, mention: 1}} = NotificationRead.summary(ctx.owner.id)
    end)
  end

  test "标读后撤下提及，按原发生回落回复且不恢复未读", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, parent} = create(ctx, ctx.owner, plain(), Ecto.UUID.generate())

      {:ok, reply} =
        CMS.Comments.reply_comment(parent, body([ctx.owner]), ctx.reader, Ecto.UUID.generate())

      [event] = events(reply)
      assert {:ok, [%{status: :completed}]} = consume(event)
      authorize = authorize(ctx, reply, event)

      assert {:ok, %{entries: [%{id: original, read_ref: ref}]}} =
               NotificationRead.page(ctx.owner.id, "mention", 10, nil, 1, authorize)

      assert {:ok, %{entries: [%{id: ^original}]}} =
               GroupherServer.Messaging.inbox_page(ctx.owner.id, :mention, 10, nil)

      assert {:ok, 1} = NotificationRead.confirm(ctx.owner.id, ref, authorize)

      assert {:ok, _} =
               CMS.Comments.update_comment(reply, plain(), 1, ctx.reader, Ecto.UUID.generate())

      [change] =
        Repo.all(
          from(e in Model.Event,
            where: e.causation_id == ^event.id and e.type == "post_comment_notice_rechecked"
          )
        )

      assert {:ok, [%{status: :completed}]} = consume(change)

      occurrence = Integer.to_string(reply.id)
      recipient = ctx.owner.id

      assert [{generation, nil}] =
               Repo.all(
                 from(n in "notice_facts",
                   prefix: "messaging",
                   join: r in "notice_reasons",
                   prefix: "messaging",
                   on: r.notice_id == n.id,
                   where: n.recipient_id == ^recipient and n.occurrence_ref == ^occurrence,
                   where: r.type == "reply" and is_nil(r.revoked_at),
                   select: {r.inbox_generation, r.email_generation}
                 )
               )

      assert is_integer(generation)

      assert {:ok, %{entries: [%{id: ^original}]}} =
               NotificationRead.page(ctx.owner.id, "notification", 10, nil, 1, authorize)

      assert {:ok, %{notification: 0, mention: 0}} =
               NotificationRead.checked_summary(ctx.owner.id, 50, authorize)

      assert {:ok, _} = EventHub.handoff(CMS.Comments.NoticeFact.registry!(), change.id, %{})
      assert {:ok, %{notification: 0, mention: 0}} = NotificationRead.summary(ctx.owner.id)
    end)
  end

  test "多条原发生共用批量读核验，来源失配拒绝整批", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      events =
        for _ <- 1..3 do
          {:ok, comment} = create(ctx, ctx.reader, plain(), Ecto.UUID.generate())
          [event] = events(comment)
          assert {:ok, [%{status: :completed}]} = consume(event)
          event
        end

      {page, sample} =
        SqlCapture.capture("comments", "inbox-page", fn ->
          Messaging.inbox_page(ctx.owner.id, :notification, 10, nil)
        end)

      assert {:ok, %{entries: [%{actor_count: 1, read_ref: ref}]}} = page

      if System.get_env("MEH04_SOURCE_SQL") == "1" do
        IO.inspect({SqlCapture.counts(sample.queries)["sql-count"], sample.elapsedUs},
          label: "comment viewer SQL"
        )
      end

      event = List.last(events)
      query = from(e in Model.Event, where: e.id == ^event.id)

      assert {1, _} =
               Repo.update_all(query,
                 set: [payload: Map.put(event.payload, "actor_id", ctx.other.id)]
               )

      assert {:error, _} = Messaging.inbox_page(ctx.owner.id, :notification, 10, nil)
      assert {:error, _} = Messaging.inbox_summary(ctx.owner.id)
      assert {:error, _} = Messaging.confirm_inbox(ctx.owner.id, ref)
    end)
  end

  test "撤下提及后旧引用即时失效，恢复原回复但不回补未读", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, parent} = create(ctx, ctx.owner, plain(), Ecto.UUID.generate())

      {:ok, reply} =
        CMS.Comments.reply_comment(parent, body([ctx.owner]), ctx.reader, Ecto.UUID.generate())

      [event] = events(reply)
      assert {:ok, [%{status: :completed}]} = consume(event)

      assert {:ok, %{entries: [%{id: original, read_ref: ref}]}} =
               Messaging.inbox_page(ctx.owner.id, :mention, 10, nil)

      assert {:ok, %{affected_count: 1}} = Messaging.confirm_inbox(ctx.owner.id, ref)

      assert {:ok, _} =
               CMS.Comments.update_comment(reply, plain(), 1, ctx.reader, Ecto.UUID.generate())

      assert {:error, _} = Messaging.confirm_inbox(ctx.owner.id, ref)
      assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.owner.id, :mention, 10, nil)
      change = Repo.get_by!(Model.Event, causation_id: event.id)
      assert {:ok, [%{status: :completed}]} = consume(change)

      assert {:ok, %{entries: [%{id: ^original, read: true}]}} =
               Messaging.inbox_page(ctx.owner.id, :notification, 10, nil)

      assert {:ok, %{unread_total_count: 0}} = Messaging.inbox_summary(ctx.owner.id)
    end)
  end

  test "仅邮件回复复核原角色和账号代次", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, user} = db_insert(:user, %{email: "reply@example.invalid"})

      assert {:ok, _} =
               Messaging.update_direct_preferences(user, Ecto.UUID.generate(), %{
                 enabled: false,
                 generation: 0
               })

      assert {:ok, _} =
               Messaging.DeliveryRoute.register(
                 user.id,
                 0,
                 user.email,
                 true,
                 Ecto.UUID.generate()
               )

      {:ok, parent} = create(ctx, user, plain(), Ecto.UUID.generate())
      {:ok, reply} = CMS.Comments.reply_comment(parent, plain(), ctx.owner, Ecto.UUID.generate())
      [event] = events(reply)
      assert {:ok, [%{status: :completed}]} = consume(event)
      assert {:ok, %{notification: 0, mention: 0}} = NotificationRead.summary(user.id)

      {notice, reason} =
        Repo.one(
          from(n in "notice_facts",
            join: r in "notice_reasons",
            on: r.notice_id == n.id,
            join: d in "notice_deliveries",
            on: d.notice_id == n.id,
            where: n.recipient_id == ^user.id and d.channel == "email" and d.state == "pending",
            select: {n.id, r.instance_ref}
          ),
          prefix: "messaging"
        )

      verify = fn ->
        Repo.transact_result(fn ->
          Messaging.DirectEmailAccess.verify_in_transaction(user.id, notice, "reply", reason)
        end)
      end

      assert {:ok, :eligible} = verify.()
      assert {:ok, _} = Messaging.DeliveryRoute.set_enabled(user.id, false, 1)
      assert {:error, :unavailable} = verify.()
    end)
  end

  test "未设置的父评论作者默认接收直属回复", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, user} = db_insert(:user)
      {:ok, parent} = create(ctx, user, plain(), Ecto.UUID.generate())
      {:ok, reply} = CMS.Comments.reply_comment(parent, plain(), ctx.owner, Ecto.UUID.generate())
      [event] = events(reply)
      assert event.payload["recipient_id"] == user.id
      assert {:ok, [%{status: :completed}]} = consume(event)
      assert {:ok, %{notification: 1, mention: 0}} = NotificationRead.summary(user.id)
    end)
  end

  test "回复只指向直属被回复者，另外的 @ 保留提及依据", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, parent} = create(ctx, ctx.reader, plain(), Ecto.UUID.generate())

      {:ok, reply} =
        CMS.Comments.reply_comment(parent, body([ctx.other]), ctx.owner, Ecto.UUID.generate())

      assert [direct, mentioned] = Enum.sort_by(events(reply), & &1.payload["recipient_id"])
      assert direct.payload["recipient_id"] == ctx.reader.id
      assert mentioned.payload["recipient_id"] == ctx.other.id
      assert direct.payload["target_ref"] == parent.id
      assert {:ok, [%{status: :completed}]} = consume(direct)
      assert {:ok, [%{status: :completed}]} = consume(mentioned)
      assert {:ok, %{notification: 1, mention: 0}} = NotificationRead.summary(ctx.reader.id)
      assert {:ok, %{notification: 0, mention: 1}} = NotificationRead.summary(ctx.other.id)

      assert {:ok, %{entries: [%{id: direct_id, activity_type: "reply"}]}} =
               Messaging.inbox_page(ctx.reader.id, :notification, 10, nil)

      assert {:ok, %{entries: [%{id: mention_id, read_ref: ref}]}} =
               Messaging.inbox_page(ctx.other.id, :mention, 10, nil)

      url = "/#{ctx.site.slug}/post/#{ctx.post.inner_id}#comment-#{reply.inner_id}"
      assert {:ok, %{url: ^url}} = Messaging.inbox_detail(ctx.reader.id, to_string(direct_id))
      assert {:ok, %{url: ^url}} = Messaging.inbox_detail(ctx.other.id, to_string(mention_id))
      assert {:error, _} = Messaging.inbox_detail(ctx.other.id, to_string(direct_id))

      assert {:ok, %{affected_count: 1}} = Messaging.confirm_inbox(ctx.other.id, ref)
    end)
  end

  test "Post 隐藏使已就绪的评论和回复扫描失效，恢复沿用展示", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, parent} = create(ctx, ctx.reader, plain(), Ecto.UUID.generate())

      {:ok, reply} =
        CMS.Comments.reply_comment(parent, plain(), ctx.owner, Ecto.UUID.generate())

      for comment <- [parent, reply] do
        [event] = events(comment)
        assert {:ok, [%{status: :completed}]} = consume(event)
      end

      assert {:ok, %{entries: [%{id: comment_id, activity_type: "comment"}]}} =
               Messaging.inbox_page(ctx.owner.id, :notification, 10, nil)

      assert {:ok, %{entries: [%{id: reply_id, activity_type: "reply"}]}} =
               Messaging.inbox_page(ctx.reader.id, :notification, 10, nil)

      item = hide_post!(ctx)

      {hidden, sample} =
        SqlCapture.capture("post-comment-inbox", "binding-hidden", fn ->
          Messaging.inbox_page(ctx.owner.id, :notification, 10, nil)
        end)

      IO.inspect({SqlCapture.counts(sample.queries)["sql-count"], sample.elapsedUs},
        label: "Post hidden inbox SQL {count, elapsed_us}"
      )

      assert {:ok, %{entries: []}} = hidden
      assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.reader.id, :notification, 10, nil)

      restore_post!(ctx, item)

      assert {:ok, %{entries: [%{id: ^comment_id, read: false}]}} =
               Messaging.inbox_page(ctx.owner.id, :notification, 10, nil)

      assert {:ok, %{entries: [%{id: ^reply_id, read: false}]}} =
               Messaging.inbox_page(ctx.reader.id, :notification, 10, nil)
    end)
  end

  test "Post 恢复使隐藏时首次建立的扫描重新纳入原评论", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, comment} = create(ctx, ctx.reader, plain(), Ecto.UUID.generate())
      [event] = events(comment)
      assert {:ok, [%{status: :completed}]} = consume(event)

      item = hide_post!(ctx)
      assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.owner.id, :notification, 10, nil)
      restore_post!(ctx, item)

      assert {:ok, %{entries: [%{activity_type: "comment", read: false}]}} =
               Messaging.inbox_page(ctx.owner.id, :notification, 10, nil)
    end)
  end

  test "回复新增提及独立发生，连续编辑不重发，移除只撤原 R", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, parent} = create(ctx, ctx.owner, plain(), Ecto.UUID.generate())
      {:ok, reply} = CMS.Comments.reply_comment(parent, plain(), ctx.reader, Ecto.UUID.generate())
      [original] = events(reply)
      assert {:ok, [%{status: :completed}]} = consume(original)

      command = Ecto.UUID.generate()

      assert {:ok, _} =
               CMS.Comments.update_comment(reply, body([ctx.owner]), 1, ctx.reader, command)

      assert {:ok, _} =
               CMS.Comments.update_comment(reply, body([ctx.owner]), 1, ctx.reader, command)

      [edit] = Enum.reject(events(reply), &(&1.id == original.id))
      assert {:ok, _} = Ecto.UUID.cast(edit.payload["occurrence_ref"])
      assert {:ok, [%{status: :completed}]} = consume(edit)
      assert {:ok, %{notification: 1, mention: 1}} = NotificationRead.summary(ctx.owner.id)
      assert {:ok, %{unread_total_count: 2}} = Messaging.inbox_summary(ctx.owner.id)

      assert {:ok, %{entries: [%{read_ref: ref}]}} =
               Messaging.inbox_page(ctx.owner.id, :mention, 10, nil)

      assert is_binary(ref)

      assert {:ok, _} =
               CMS.Comments.update_comment(
                 reply,
                 body([ctx.owner, ctx.owner]),
                 2,
                 ctx.reader,
                 Ecto.UUID.generate()
               )

      assert length(events(reply)) == 2

      assert {:ok, _} =
               CMS.Comments.update_comment(reply, plain(), 3, ctx.reader, Ecto.UUID.generate())

      check = Repo.get_by!(Model.Event, causation_id: edit.id)
      assert {:ok, [%{status: :completed}]} = consume(check)
      assert {:ok, %{notification: 1, mention: 0}} = NotificationRead.summary(ctx.owner.id)
    end)
  end

  test "父文章审核阻断期间只记原范围，最后解除时冻结当前 R 和偏好", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      assert {:error, :rollback} =
               Repo.transact_result(fn ->
                 decide = reviewer(ctx)

                 assert {:ok, _} = decide.(:reject, Ecto.UUID.generate())

                 create_command = Ecto.UUID.generate()

                 # 作者可读取受审文章的回执，但审核解除前不能向其他人投递。
                 content = body([ctx.reader])
                 assert {:ok, comment} = create(ctx, ctx.owner, content, create_command)
                 assert {:ok, replay} = create(ctx, ctx.owner, content, create_command)
                 assert replay.id == comment.id

                 receipt = Repo.get_by!(CMS.Model.CommandReceipt, command_id: create_command)
                 assert Repo.get_by!(CMS.Model.Comment, article_id: ctx.post.id).id == comment.id

                 assert receipt.operation_ref ==
                          Repo.get_by!(Model.Event,
                            type: "post_comment_started",
                            operation_ref: receipt.operation_ref
                          ).operation_ref

                 assert events(comment) == []
                 refute Repo.get_by(Receipt, source_ref: Integer.to_string(comment.id))

                 for {enabled, generation} <- [{false, 1}, {true, 2}] do
                   assert {:ok, _} =
                            Messaging.update_direct_preferences(
                              ctx.reader,
                              Ecto.UUID.generate(),
                              %{enabled: enabled, generation: generation}
                            )
                 end

                 command = Ecto.UUID.generate()
                 assert {:ok, _} = decide.(:approve, command)
                 [original] = events(comment)
                 assert original.payload["generation"] == 3

                 assert original.operation_ref ==
                          Repo.get_by!(CMS.Model.CommandReceipt, command_id: command).operation_ref

                 assert original.payload["occurrence_ref"] == Integer.to_string(comment.id)
                 assert {:ok, _} = decide.(:approve, command)
                 assert [^original] = events(comment)
                 {:error, :rollback}
               end)
    end)
  end

  test "父级与收件人复核按原事件逐条登记，核对批量 SQL", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      decide = reviewer(ctx)

      for size <- [1, 3] do
        authors = if size == 1, do: [ctx.reader], else: [ctx.reader, ctx.other]

        for author <- authors do
          assert {:ok, _} =
                   create(
                     ctx,
                     author,
                     body([ctx.owner, ctx.other]),
                     Ecto.UUID.generate()
                   )
        end

        change = Ecto.UUID.generate()

        {result, parent} =
          SqlCapture.capture("parent", "comment", fn -> decide.(:reject, change) end)

        assert {:ok, _} = result

        operation =
          Repo.get_by!(CMS.Model.CommandReceipt, command_id: change).operation_ref

        drain_review(operation)

        assert Repo.aggregate(
                 from(e in Model.Event,
                   where:
                     e.operation_ref == ^operation and
                       e.type == "post_comment_notice_rechecked"
                 ),
                 :count
               ) == if(size == 1, do: 2, else: 5)

        assert {:ok, _} = decide.(:approve, Ecto.UUID.generate())

        {result, recipient} =
          SqlCapture.capture("recipient", "comment", fn ->
            Messaging.update_direct_preferences(ctx.owner, Ecto.UUID.generate(), %{
              enabled: false,
              generation: size
            })
          end)

        assert {:ok, %{"operation_ref" => operation}} = result

        assert Repo.aggregate(
                 from(e in Model.Event,
                   where:
                     e.operation_ref == ^operation and
                       e.type == "post_comment_notice_rechecked"
                 ),
                 :count
               ) == if(size == 1, do: 1, else: 2)

        assert {:ok, _} =
                 Messaging.update_direct_preferences(
                   ctx.owner,
                   Ecto.UUID.generate(),
                   %{enabled: true, generation: size + 1}
                 )

        for {name, sample} <- [parent: parent, recipient: recipient] do
          IO.inspect(
            {name, size, SqlCapture.counts(sample.queries)["sql-count"], sample.elapsedUs},
            label: "comment scale"
          )
        end
      end
    end)
  end

  test "未设置用户默认接收提及，首次确认启用保留原依据", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, user} =
        db_insert(:user, login: "legacy_" <> String.slice(Ecto.UUID.generate(), 0, 12))

      {:ok, comment} = create(ctx, ctx.owner, body([user]), Ecto.UUID.generate())
      [original] = events(comment)
      assert %{"generation" => 1, "enabled" => true} = original.payload

      assert {:ok, _} =
               Messaging.update_direct_preferences(user, Ecto.UUID.generate(), %{
                 enabled: true,
                 generation: 0
               })

      assert {:ok, [%{status: :completed}]} = consume(original)
      assert {:ok, %{notification: 0, mention: 1}} = NotificationRead.summary(user.id)
    end)
  end

  test "审核父评论同时复核直属回复，关闭渠道后恢复已读历史", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      reviewer = ctx.other

      %Passport.Model.GlobalPassport{}
      |> Passport.Model.GlobalPassport.changeset(%{
        user_id: reviewer.id,
        permissions: %{"review.platform.decide" => true}
      })
      |> Repo.insert!()

      {:ok, parent} = create(ctx, ctx.owner, plain(), Ecto.UUID.generate())

      {:ok, child} =
        CMS.Comments.reply_comment(parent, body([ctx.owner]), ctx.reader, Ecto.UUID.generate())

      [event] = events(child)
      assert {:ok, [%{status: :completed}]} = consume(event)
      authorize = authorize(ctx, child, event)

      assert {:ok, %{entries: [%{id: original, read_ref: ref}]}} =
               NotificationRead.page(ctx.owner.id, "mention", 10, nil, 1, authorize)

      assert {:ok, 1} = NotificationRead.confirm(ctx.owner.id, ref, authorize)

      review = fn action ->
        command = Ecto.UUID.generate()

        {result, sample} =
          SqlCapture.capture("parent", "reply", fn ->
            CMS.decide_review_target(
              "comment:#{parent.id}",
              "platform",
              action,
              reviewer,
              command
            )
          end)

        assert {:ok, _} = result

        IO.inspect({action, SqlCapture.counts(sample.queries)["sql-count"], sample.elapsedUs},
          label: "parent reply SQL"
        )

        operation = Repo.get_by!(CMS.Model.CommandReceipt, command_id: command).operation_ref

        if action == :reject do
          assert {:error, :unavailable} =
                   NotificationRead.page(ctx.owner.id, "mention", 10, nil, 1, authorize)
        end

        drain_review(operation)

        [check] =
          Repo.all(
            from(e in Model.Event,
              where: e.causation_id == ^event.id and e.operation_ref == ^operation
            )
          )

        assert {:ok, [%{status: :completed}]} = consume(check)
      end

      review.(:reject)

      assert {:ok, %{entries: []}} =
               NotificationRead.page(ctx.owner.id, "mention", 10, nil, 1, authorize)

      review.(:approve)

      assert {:ok, %{entries: [%{id: ^original, unread: false}]}} =
               NotificationRead.page(ctx.owner.id, "mention", 10, nil, 1, authorize)

      review.(:reject)

      assert {:ok, _} =
               Messaging.update_direct_preferences(ctx.owner, Ecto.UUID.generate(), %{
                 enabled: false,
                 generation: 1
               })

      review.(:approve)

      assert {:ok, %{entries: [%{id: ^original, unread: false}]}} =
               NotificationRead.page(ctx.owner.id, "mention", 10, nil, 1, authorize)

      assert {:ok, %{notification: 0, mention: 0}} = NotificationRead.summary(ctx.owner.id)
    end)
  end

  test "关闭直接渠道与重开保留已确认未读历史", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, comment} = create(ctx, ctx.reader, body([ctx.owner]), Ecto.UUID.generate())
      [original] = events(comment)
      assert {:ok, [%{status: :completed}]} = consume(original)
      assert {:ok, %{notification: 0, mention: 1}} = NotificationRead.summary(ctx.owner.id)

      assert {:ok, %{entries: [%{read_ref: ref}]}} =
               Messaging.inbox_page(ctx.owner.id, :mention, 10, nil)

      command = Ecto.UUID.generate()
      params = %{enabled: false, generation: 1}
      assert {:ok, result} = Messaging.update_direct_preferences(ctx.owner, command, params)
      assert {:ok, ^result} = Messaging.update_direct_preferences(ctx.owner, command, params)
      check = Repo.get_by!(Model.Event, causation_id: original.id)
      assert {:error, _} = Messaging.confirm_inbox(ctx.owner.id, ref)
      assert {:ok, %{unread_total_count: 1}} = Messaging.inbox_summary(ctx.owner.id)

      assert {:ok, _} =
               Messaging.update_direct_preferences(ctx.owner, Ecto.UUID.generate(), %{
                 enabled: true,
                 generation: 2
               })

      assert {:ok, [%{status: :completed}]} = consume(check)
      assert {:ok, %{notification: 0, mention: 1}} = NotificationRead.summary(ctx.owner.id)
    end)
  end

  test "原设置关闭再开后迟到不补发", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, comment} = create(ctx, ctx.reader, body([ctx.owner]), Ecto.UUID.generate())
      [original] = events(comment)
      assert original.payload["generation"] == 1

      for {enabled, generation} <- [{false, 1}, {true, 2}] do
        assert {:ok, _} =
                 Messaging.update_direct_preferences(ctx.owner, Ecto.UUID.generate(), %{
                   enabled: enabled,
                   generation: generation
                 })
      end

      assert {:ok, [%{status: :completed}]} = consume(original)
      assert {:ok, %{notification: 0, mention: 0}} = NotificationRead.summary(ctx.owner.id)
    end)
  end

  test "原评论事务失败回滚事件与提及凭据，旧范围迟到不显示", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      id = Ecto.UUID.generate()

      assert {:error, {:abort, comment_id, event_id}} =
               Repo.transact_result(fn ->
                 {:ok, comment} = create(ctx, ctx.reader, body([ctx.owner]), id)
                 [event] = events(comment)
                 {:error, {:abort, comment.id, event.id}}
               end)

      refute Repo.get(Model.Event, event_id)
      refute Repo.get(CMS.Model.Comment, comment_id)
      refute Repo.get_by(Receipt, source_ref: Integer.to_string(comment_id))
      {:ok, comment} = create(ctx, ctx.reader, body([ctx.owner]), id)
      [event] = events(comment)
      assert {:ok, _} = CMS.Comments.delete_comment(comment, ctx.reader, Ecto.UUID.generate())
      assert {:ok, [%{status: :completed}]} = consume(event)
      assert {:ok, %{notification: 0, mention: 0}} = NotificationRead.summary(ctx.owner.id)
    end)
  end

  test "停流期间撤下 R1 再加入 R2，反序消费只展示 R2 和原回复", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, parent} = create(ctx, ctx.owner, plain(), Ecto.UUID.generate())

      {:ok, reply} =
        CMS.Comments.reply_comment(parent, body([ctx.owner]), ctx.reader, Ecto.UUID.generate())

      [first] = events(reply)

      assert {:ok, _} =
               CMS.Comments.update_comment(reply, plain(), 1, ctx.reader, Ecto.UUID.generate())

      assert {:ok, %{entries: []}} = CMS.Mentions.mentions(ctx.site.slug, {:comment, reply.id})

      assert {:ok, _} =
               CMS.Comments.update_comment(
                 reply,
                 body([ctx.owner]),
                 2,
                 ctx.reader,
                 Ecto.UUID.generate()
               )

      [second] = Enum.reject(events(reply), &(&1.id == first.id))
      refute second.payload["relation_ref"] == first.payload["relation_ref"]

      assert {:ok, %{entries: [%{id: current}]}} =
               CMS.Mentions.mentions(ctx.site.slug, {:comment, reply.id})

      assert current == second.payload["relation_ref"]
      check = Repo.get_by!(Model.Event, causation_id: first.id)

      for event <- [second, check, first] do
        assert {:ok, [%{status: :completed}]} = consume(event)
      end

      assert {:ok, %{notification: 1, mention: 1}} = NotificationRead.summary(ctx.owner.id)
      assert {:ok, _} = CMS.Comments.delete_comment(reply, ctx.reader, Ecto.UUID.generate())

      for event <- [first, second] do
        change =
          Repo.one!(
            from(e in Model.Event,
              where: e.causation_id == ^event.id and e.operation_ref != ^check.operation_ref
            )
          )

        assert {:ok, [%{status: :completed}]} = consume(change)
      end

      assert {:ok, %{notification: 0, mention: 0}} = NotificationRead.summary(ctx.owner.id)
    end)
  end

  test "临时失权隐藏已读行，原范围恢复后沿用行和阅读结果", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, comment} = create(ctx, ctx.reader, body([ctx.owner]), Ecto.UUID.generate())
      [event] = events(comment)
      assert {:ok, [%{status: :completed}]} = consume(event)
      verify = authorize(ctx, comment, event)

      assert {:ok, %{entries: [%{id: id, read_ref: ref}]}} =
               NotificationRead.page(ctx.owner.id, "mention", 10, nil, 1, verify)

      assert {:ok, 1} = NotificationRead.confirm(ctx.owner.id, ref, verify)
      assert {:ok, item} = CMS.Articles.trash(ctx.post, ctx.owner)

      assert {:error, :unavailable} =
               NotificationRead.page(ctx.owner.id, "mention", 10, nil, 1, verify)

      assert {:ok, _} = CMS.Articles.restore_trashed(item.hash_id, ctx.owner)

      assert {:ok, %{entries: [%{id: ^id}]}} =
               NotificationRead.page(ctx.owner.id, "mention", 10, nil, 1, verify)

      assert {:ok, %{notification: 0, mention: 0}} =
               NotificationRead.checked_summary(ctx.owner.id, 50, verify)
    end)
  end

  test "直属回复证据暂缺时保留工作，恢复后无新事件也能补查", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, parent} = create(ctx, ctx.owner, plain(), Ecto.UUID.generate())

      {:ok, reply} =
        CMS.Comments.reply_comment(parent, body([ctx.owner]), ctx.reader, Ecto.UUID.generate())

      [event] = events(reply)
      link = Repo.get_by!(CMS.Model.CommentReply, comment_id: reply.id)
      Repo.delete!(link)
      assert {:ok, [%{status: :pending}]} = consume(event)
      work = Repo.get_by!(Model.WorkItem, event_id: event.id)
      assert work.last_error_code == "unknown_role"
      assert {:ok, %{notification: 0, mention: 0}} = NotificationRead.summary(ctx.owner.id)
      Repo.insert!(Ecto.put_meta(link, state: :built))

      Repo.update_all(from(w in Model.WorkItem, where: w.id == ^work.id),
        set: [available_at: DateTime.utc_now(:second)]
      )

      assert [%{id: event_id}] = events(reply)
      assert event_id == event.id
      {outcome, sample} = SqlCapture.capture("comment", "recovery", fn -> consume(event) end)
      assert {:ok, [%{status: :completed}]} = outcome

      IO.inspect({SqlCapture.counts(sample.queries)["sql-count"], sample.elapsedUs},
        label: "comment recovery SQL"
      )

      assert {:ok, %{notification: 0, mention: 1}} = NotificationRead.summary(ctx.owner.id)
    end)
  end

  test "超过明确给定的等待期限后隔离，迟到工作不补送", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, comment} = create(ctx, ctx.reader, body([ctx.owner]), Ecto.UUID.generate())
      [event] = events(comment)

      assert {:ok, wait} =
               Messaging.NotificationWait.defer(%{
                 recipient_id: ctx.owner.id,
                 scope: {:binding, event.payload["scope_ref"]},
                 occurrence: {:comment, comment.id},
                 occurred_at: event.occurred_at,
                 generation: event.payload["generation"],
                 state: :suspended,
                 due_at: nil,
                 expires_at: DateTime.add(event.occurred_at, 1, :microsecond)
               })

      assert {:ok, :isolated} =
               Messaging.NotificationWait.recover(ctx.owner.id, wait, fn _ -> flunk("expired") end)

      assert {:ok, [%{status: :pending}]} = consume(event)
      assert {:ok, %{notification: 0, mention: 0}} = NotificationRead.summary(ctx.owner.id)
    end)
  end

  test "审核解除复用同版编辑发生，隔离路由只核验原事件", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      decide = reviewer(ctx)
      {:ok, comment} = create(ctx, ctx.owner, plain(), Ecto.UUID.generate())

      assert {:ok, _} =
               CMS.Comments.update_comment(
                 comment,
                 body([ctx.reader]),
                 1,
                 ctx.owner,
                 Ecto.UUID.generate()
               )

      [edit] = events(comment)
      assert {:ok, _} = decide.(:reject, Ecto.UUID.generate())
      assert {:ok, _} = decide.(:approve, Ecto.UUID.generate())
      assert [%{id: id}] = events(comment)
      assert id == edit.id
      assert {:ok, [%{status: :completed}]} = consume(edit)

      assert {:ok, %{notification: 0, mention: 1}} =
               NotificationRead.summary(ctx.reader.id)
    end)
  end

  for count <- [1, 51, 101] do
    @tag count: count
    test "父评论审核复核 #{count} 条直属回复，恢复重放保持原绑定和原事件", ctx do
      Sandbox.unboxed_run(Repo, fn ->
        %Passport.Model.GlobalPassport{}
        |> Passport.Model.GlobalPassport.changeset(%{
          user_id: ctx.other.id,
          permissions: %{"review.platform.decide" => true}
        })
        |> Repo.insert!()

        {:ok, parent} = create(ctx, ctx.owner, plain(), Ecto.UUID.generate())

        instance =
          Repo.one!(
            from(i in BindingInstance,
              where: i.physical_binding_id == ^ctx.binding.id and is_nil(i.closed_at)
            )
          )

        sources =
          for _ <- 1..ctx.count do
            {:ok, child} =
              CMS.Comments.reply_comment(parent, plain(), ctx.reader, Ecto.UUID.generate())

            [source] = events(child)
            assert source.payload["scope_ref"] == instance.id
            assert source.payload["physical_binding_id"] == ctx.binding.id
            assert source.payload["target_ref"] == parent.id
            source
          end

        {:ok, other} = create(ctx, ctx.owner, plain(), Ecto.UUID.generate())
        {:ok, _} = CMS.Comments.reply_comment(other, plain(), ctx.reader, Ecto.UUID.generate())
        expected = Map.new(sources, &{&1.id, &1.suboperation_ref})
        assert map_size(expected) == ctx.count

        for action <- [:reject, :approve] do
          command = Ecto.UUID.generate()

          review = fn ->
            CMS.decide_review_target(
              "comment:#{parent.id}",
              "platform",
              action,
              ctx.other,
              command
            )
          end

          {result, sample} = SqlCapture.capture("parent", "reply-page", review)
          assert {:ok, _} = result
          assert {:ok, _} = review.()
          operation = Repo.get_by!(CMS.Model.CommandReceipt, command_id: command).operation_ref

          assert [] ==
                   Repo.all(
                     from(e in Model.Event,
                       where:
                         e.operation_ref == ^operation and
                           e.type == "post_comment_notice_rechecked"
                     )
                   )

          {pages, worker} =
            SqlCapture.capture("parent", "drain", fn -> drain_review(operation) end)

          IO.inspect(
            {ctx.count, action, SqlCapture.counts(worker.queries)["sql-count"], worker.elapsedUs},
            label: "review drain SQL"
          )

          assert pages == div(ctx.count, 50) + 1

          if ctx.count == 51 do
            assert_continuation(operation)
          end

          checks =
            Repo.all(
              from(e in Model.Event,
                where: e.operation_ref == ^operation and e.type == "post_comment_notice_rechecked"
              )
            )

          assert length(checks) == ctx.count
          assert Map.new(checks, &{&1.causation_id, &1.suboperation_ref}) == expected
          assert Enum.all?(checks, &(&1.payload["origin_ref"] == &1.causation_id))
          counts = SqlCapture.counts(sample.queries)

          IO.inspect(
            {ctx.count, action, counts["sql-count"], counts["select-count"], sample.elapsedUs},
            label: "parent review SQL"
          )
        end
      end)
    end
  end

  test "首页提交后同秒迟到的来源不会使合法续页失效", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, parent} = create(ctx, ctx.owner, plain(), Ecto.UUID.generate())
      operation = Ecto.UUID.generate()

      sources =
        for _ <- 1..51 do
          {:ok, reply} =
            CMS.Comments.reply_comment(parent, plain(), ctx.reader, Ecto.UUID.generate())

          [source] = events(reply)
          source.id
        end

      assert {:ok, _} =
               Repo.transact_result(fn ->
                 CMS.Comments.NoticeReview.request(ctx.post.id, parent.id, operation)
               end)

      first =
        Repo.get_by!(Model.Event, operation_ref: operation, type: "post_comment_review_page")

      hidden =
        Repo.one!(
          from(e in Model.Event, where: e.id in ^sources, order_by: e.business_key, limit: 1)
        )

      late = from(e in Model.Event, where: e.id == ^hidden.id)

      assert {1, _} =
               Repo.update_all(late, set: [occurred_at: DateTime.add(first.occurred_at, 1)])

      consume_page(first)
      assert {1, _} = Repo.update_all(late, set: [occurred_at: first.occurred_at])

      assert drain_review(operation, 1) == 2

      assert Repo.aggregate(
               from(e in Model.Event,
                 where:
                   e.operation_ref == ^operation and e.type == "post_comment_notice_rechecked" and
                     e.causation_id in ^sources
               ),
               :count
             ) == 50
    end)
  end

  test "同次操作跨秒重复复核沿用原时间，拒绝错操作和跳页", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, comment} = create(ctx, ctx.reader, body([ctx.owner]), Ecto.UUID.generate())
      [source] = events(comment)
      registry = CMS.Comments.NoticeFact.registry!()
      operation = Ecto.UUID.generate()
      time = DateTime.add(DateTime.utc_now(:second), -2)
      target = comment.id

      data = %{
        article_ref: ctx.post.id,
        target_ref: target,
        change_ref: operation,
        cursor: "first"
      }

      meta = %EventHub.Meta{
        operation_ref: operation,
        suboperation_ref: Integer.to_string(target),
        occurred_at: time
      }

      assert {:ok, :checked} =
               Repo.transact_result(fn ->
                 assert {:ok, original} =
                          EventHub.persist(registry, :post_comment_review_page, 1, data, meta)

                 assert {:ok, ^original} =
                          CMS.Comments.NoticeReview.request(ctx.post.id, target, operation)

                 assert {:ok, :checked} =
                          CMS.Comments.NoticeReview.enqueue(registry, [source], operation, time)

                 assert {:ok, :checked} =
                          CMS.Comments.NoticeReview.enqueue(
                            registry,
                            [source],
                            operation,
                            DateTime.utc_now(:second)
                          )

                 assert Repo.get_by!(Model.Event, causation_id: source.id).occurred_at == time

                 child = %{
                   original
                   | payload: %{data | cursor: source.business_key},
                     meta: %{meta | causation_id: original.id}
                 }

                 assert {:error, {:failed, :invalid_source}} =
                          CMS.Comments.NoticeReview.handle(child, %{item_key: "main"})

                 different = Ecto.UUID.generate()

                 assert {:ok, parent} =
                          EventHub.persist(
                            registry,
                            :post_comment_review_page,
                            1,
                            %{data | change_ref: different},
                            %{meta | operation_ref: different}
                          )

                 assert {:error, {:failed, :invalid_source}} =
                          CMS.Comments.NoticeReview.handle(
                            %{child | meta: %{child.meta | causation_id: parent.id}},
                            %{item_key: "main"}
                          )

                 {:ok, :checked}
               end)
    end)
  end

  test "同一首页并发领取只完成一次，重放只保留一份原去向", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, comment} = create(ctx, ctx.reader, body([ctx.owner]), Ecto.UUID.generate())
      [origin] = events(comment)
      operation = Ecto.UUID.generate()
      registry = CMS.Comments.NoticeFact.registry!()

      assert {:ok, _} =
               Repo.transact_result(fn ->
                 CMS.Comments.NoticeFact.finish_review(%{target: comment}, operation)
               end)

      page = Repo.get_by!(Model.Event, operation_ref: operation, type: "post_comment_review_page")

      assert {:ok, _} = EventHub.handoff(registry, page.id, %{})
      work = Repo.get_by!(Model.WorkItem, event_id: page.id)

      tasks =
        for _ <- 1..2 do
          Task.async(fn -> Sandbox.unboxed_run(Repo, fn -> WorkItems.claim(work.id) end) end)
        end

      results = Task.await_many(tasks)
      assert [{:ok, claim}] = Enum.filter(results, &match?({:ok, _}, &1))
      assert {:error, :not_claimable} in results
      assert {:ok, [%{status: :completed}]} = Runner.run(registry, :post_comment_review, [claim])
      assert {:ok, _} = EventHub.handoff(registry, page.id, %{})
      assert {:error, :not_claimable} = WorkItems.claim(work.id)

      assert [%{causation_id: id}] =
               Repo.all(
                 from(e in Model.Event,
                   where:
                     e.operation_ref == ^operation and e.type == "post_comment_notice_rechecked"
                 )
               )

      assert id == origin.id
    end)
  end

  defp assert_continuation(operation) do
    registry = CMS.Comments.NoticeFact.registry!()

    page =
      Repo.one!(
        from(e in Model.Event,
          where:
            e.operation_ref == ^operation and e.type == "post_comment_review_page" and
              not is_nil(e.causation_id)
        )
      )

    assert {:ok, child} = EventHub.source_event(registry, page.id, :post_comment_review_page, 1)
    forged = %{child | payload: %{child.payload | cursor: child.payload.cursor <> "x"}}

    assert {:error, {:failed, :invalid_source}} =
             CMS.Comments.NoticeReview.handle(forged, %{item_key: "main"})

    assert {:error, :rollback} =
             Repo.transact_result(fn ->
               Repo.update_all(from(e in Model.Event, where: e.id == ^page.causation_id),
                 set: [operation_ref: Ecto.UUID.generate()]
               )

               assert {:error, {:failed, :invalid_source}} =
                        CMS.Comments.NoticeReview.handle(child, %{item_key: "main"})

               {:error, :rollback}
             end)
  end

  defp drain_review(operation, pages \\ 0) do
    from(e in Model.Event,
      where:
        e.operation_ref == ^operation and e.type == "post_comment_review_page" and
          e.dispatch_status == :pending
    )
    |> Repo.one()
    |> case do
      nil ->
        pages

      event ->
        consume_page(event)
        drain_review(operation, pages + 1)
    end
  end

  defp consume_page(event) do
    registry = CMS.Comments.NoticeFact.registry!()
    assert {:ok, _} = EventHub.handoff(registry, event.id, %{})

    work =
      Repo.get_by!(Model.WorkItem, event_id: event.id, listener_key: "post_comment_review")

    assert {:ok, claim} = WorkItems.claim(work.id)

    assert {:ok, [%{status: :completed}]} =
             Runner.run(registry, :post_comment_review, [claim])

    assert {:ok, _} = EventHub.handoff(registry, event.id, %{})
    assert {:error, :not_claimable} = WorkItems.claim(work.id)
  end

  test "跨镜像保留连续提及，移除后原范围撤回且审核解除成功", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, other} = mock_community(ctx.owner)

      assert {:ok, _} =
               CMS.Articles.mirror(
                 other,
                 ctx.post.id,
                 [],
                 ctx.owner,
                 ctx.site,
                 Ecto.UUID.generate()
               )

      {:ok, comment} = create(ctx, ctx.reader, body([ctx.owner]), Ecto.UUID.generate())
      [origin] = events(comment)
      assert {:ok, [%{status: :completed}]} = consume(origin)
      ref = origin.payload["relation_ref"]
      scope = origin.payload["scope_ref"]

      edit = fn version, content ->
        CMS.Comments.update_comment_result(
          comment,
          content,
          version,
          ctx.reader,
          Ecto.UUID.generate(),
          other.slug
        )
      end

      assert {:ok, _} = edit.(1, body([ctx.owner, ctx.owner]))

      assert %{comment_version: 2, occurrences_count: 2, source_binding_ref: ^scope} =
               Repo.get!(CMS.Model.Mentions.Relation, ref)

      assert [event] = events(comment)
      assert event.id == origin.id

      assert {:ok, _} = edit.(2, plain())
      refute Repo.get(CMS.Model.Mentions.Relation, ref)
      assert Repo.get_by!(Receipt, instance_id: ref, scope_ref: scope).revoked_at
      change = Repo.get_by!(Model.Event, causation_id: origin.id)
      assert {:ok, [%{status: :completed}]} = consume(change)
      assert {:ok, %{notification: 1, mention: 0}} = NotificationRead.summary(ctx.owner.id)

      decide = reviewer(ctx)
      assert {:ok, _} = decide.(:reject, Ecto.UUID.generate())
      assert {:ok, _} = decide.(:approve, Ecto.UUID.generate())
      assert [%{id: id}] = events(comment)
      assert id == origin.id
    end)
  end

  test "镜像 Y 编辑不改原 X 发生，X 解绑后仍可编辑且不补开通知", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, other} = mock_community(ctx.owner)

      assert {:ok, _} =
               CMS.Articles.mirror(
                 other,
                 ctx.post.id,
                 [],
                 ctx.owner,
                 ctx.site,
                 Ecto.UUID.generate()
               )

      {:ok, comment} = create(ctx, ctx.reader, plain(), Ecto.UUID.generate())
      [origin] = events(comment)

      edit = fn version ->
        CMS.Comments.update_comment_result(
          comment,
          body([ctx.other]),
          version,
          ctx.reader,
          Ecto.UUID.generate(),
          other.slug
        )
      end

      assert {:ok, _} = edit.(1)
      assert [^origin] = events(comment)
      assert {:ok, %{entries: [edge]}} = CMS.Mentions.mentions(other.slug, {:comment, comment.id})
      assert edge.target.login == ctx.other.login

      assert {:ok, :done} =
               CMS.Articles.unmirror(ctx.site, ctx.post.id, ctx.owner, Ecto.UUID.generate())

      assert {:ok, _} = edit.(2)
      assert [^origin] = events(comment)
      assert {:ok, [%{status: :completed}]} = consume(origin)
      assert {:ok, %{notification: 0, mention: 0}} = NotificationRead.summary(ctx.owner.id)
      assert {:ok, %{notification: 0, mention: 0}} = NotificationRead.summary(ctx.other.id)
    end)
  end

  test "父评论审核阻断时编辑子回复新增提及，解除后只认领一次", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      %Passport.Model.GlobalPassport{}
      |> Passport.Model.GlobalPassport.changeset(%{
        user_id: ctx.other.id,
        permissions: %{"review.platform.decide" => true}
      })
      |> Repo.insert!()

      {:ok, parent} = create(ctx, ctx.owner, plain(), Ecto.UUID.generate())
      {:ok, child} = CMS.Comments.reply_comment(parent, plain(), ctx.reader, Ecto.UUID.generate())
      [original] = events(child)

      review = fn action, command ->
        CMS.decide_review_target("comment:#{parent.id}", "platform", action, ctx.other, command)
      end

      assert {:ok, _} = review.(:reject, Ecto.UUID.generate())

      assert {:ok, _} =
               CMS.Comments.update_comment(
                 child,
                 body([ctx.owner]),
                 1,
                 ctx.reader,
                 Ecto.UUID.generate()
               )

      assert [^original] = events(child)
      command = Ecto.UUID.generate()
      assert {:ok, _} = review.(:approve, command)
      assert {:ok, _} = review.(:approve, command)
      assert [edit] = Enum.reject(events(child), &(&1.id == original.id))
      assert edit.payload["scope_ref"] == original.payload["scope_ref"]
      assert edit.payload["selection_ref"] == 2
      assert {:ok, [%{status: :completed}]} = consume(edit)
      assert {:ok, %{notification: 0, mention: 1}} = NotificationRead.summary(ctx.owner.id)
    end)
  end

  test "父评论墓碑终止已投递和迟到的子回复通知", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, parent} = create(ctx, ctx.owner, plain(), Ecto.UUID.generate())

      {:ok, first} =
        CMS.Comments.reply_comment(parent, body([ctx.owner]), ctx.reader, Ecto.UUID.generate())

      {:ok, second} =
        CMS.Comments.reply_comment(parent, plain(), ctx.reader, Ecto.UUID.generate())

      [delivered] = events(first)
      [delayed] = events(second)
      assert {:ok, [%{status: :completed}]} = consume(delivered)
      assert {:ok, %{notification: 0, mention: 1}} = NotificationRead.summary(ctx.owner.id)
      assert {:ok, _} = CMS.Comments.delete_comment(parent, ctx.owner, Ecto.UUID.generate())

      for source <- [delivered, delayed] do
        check = Repo.get_by!(Model.Event, causation_id: source.id)
        assert {:ok, [%{status: :completed}]} = consume(check)
      end

      assert {:ok, [%{status: :completed}]} = consume(delayed)
      assert {:ok, %{notification: 0, mention: 0}} = NotificationRead.summary(ctx.owner.id)
    end)
  end

  defp hide_post!(ctx) do
    assert {:ok, item} =
             CMS.hide_community_trash(
               ctx.site.slug,
               :post,
               ctx.post.id,
               ctx.owner,
               Ecto.UUID.generate()
             )

    item
  end

  defp restore_post!(ctx, item) do
    assert {:ok, _} =
             CMS.restore_community_trash(
               ctx.site.slug,
               :post,
               ctx.post.id,
               item.id,
               item.record_revision,
               ctx.owner,
               Ecto.UUID.generate()
             )
  end

  defp reviewer(ctx) do
    reviewer = ctx.other

    %CMS.Model.CommunityAdmin{}
    |> CMS.Model.CommunityAdmin.changeset(%{
      user_id: reviewer.id,
      community_id: ctx.site.id,
      permissions: %{"review.decide" => true}
    })
    |> Repo.insert!()

    fn action, command ->
      CMS.decide_review_target(
        "article:#{ctx.post.id}",
        "community:#{ctx.site.id}",
        action,
        reviewer,
        command
      )
    end
  end

  defp authorize(ctx, reply, event) do
    fn ids ->
      query =
        CMS.Gate.scope(
          CMS.Model.Comment,
          ctx.owner,
          :read,
          CMS.Gate.Context.Scope.Comment.for_thread(:post, community_id: ctx.site.id)
        )

      public =
        CMS.Gate.scope(
          CMS.Model.Comment,
          nil,
          :read,
          CMS.Gate.Context.Scope.Comment.for_thread(:post, community_id: ctx.site.id)
        )

      targets = [reply.id, reply.reply_to_comment_id] -- [nil]

      visible =
        Repo.aggregate(
          from(c in query,
            where: c.id in ^targets and c.id in subquery(from(p in public, select: p.id))
          ),
          :count
        ) == length(targets)

      scope = event.payload["scope_ref"]
      ref = Integer.to_string(reply.id)

      visible_ids =
        if visible do
          Repo.all(
            from(n in "notice_facts",
              where:
                n.id in ^ids and n.scope_ref == ^scope and n.recipient_id == ^ctx.owner.id and
                  n.occurrence_ref == ^ref,
              select: n.id
            ),
            prefix: "messaging"
          )
        else
          []
        end

      {:ok, 1, MapSet.new(visible_ids)}
    end
  end

  defp create(ctx, user, body, command) do
    CMS.Comments.create_comment(ctx.site, :post, ctx.binding.inner_id, body, user, command)
  end

  defp events(comment) do
    Repo.all(
      from(e in Model.Event,
        where:
          e.type == "post_comment_noticed" and
            fragment("?->>'comment_id' = ?", e.payload, ^Integer.to_string(comment.id))
      )
    )
  end

  defp plain do
    GroupherServer.Support.Factory.Articles.body_bag(
      Jason.encode!([
        %{"type" => "p", "id" => "p1", "children" => [%{"text" => "这是一条需要文章作者处理的普通评论"}]}
      ])
    )
  end

  defp body(users) do
    nodes =
      Enum.map(users, fn user ->
        %{
          "type" => "mention",
          "key" => "user:#{user.login}",
          "children" => [%{"text" => user.login}]
        }
      end)

    GroupherServer.Support.Factory.Articles.body_bag(
      Jason.encode!([%{"type" => "p", "id" => "p1", "children" => nodes}])
    )
  end

  defp consume(event) do
    registry = CMS.Comments.NoticeFact.registry!()
    assert {:ok, _} = EventHub.handoff(registry, event.id, %{})
    work = Repo.get_by!(Model.WorkItem, event_id: event.id, listener_key: "post_comment_notice")
    {:ok, claim} = WorkItems.claim(work.id)
    Runner.run(registry, :post_comment_notice, [claim])
  end
end
