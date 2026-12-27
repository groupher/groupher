defmodule GroupherServer.Test.Messaging.InteractionInboxTest do
  @moduledoc "真实反应命令、原事件及专用领取队列的站内交接。"
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Messaging, Performance}
  alias CMS.Interactions
  alias CMS.Interactions.Model.NoticeOrigin
  alias CMS.Articles.BindingInstances
  alias CMS.Model.{ArticleBinding, BindingInstance}
  alias CMS.Interactions.{Consumers, Model.ConsumerTodo, Model.InteractionEvent}
  alias CMS.Model.{CommandReceipt, CommunitySubscriber}
  alias CMS.Outbox.InteractionDispatcher
  alias Messaging.NotificationStore
  alias Performance.SqlCapture

  setup do
    key = :interaction_inbox_joint
    previous = Application.fetch_env(:groupher_server, key)
    Application.put_env(:groupher_server, key, true)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:groupher_server, key, value)
        :error -> Application.delete_env(:groupher_server, key)
      end
    end)

    {community, post, _, owner} = mock_article(:post)
    {:ok, actor} = db_insert(:user)
    {:ok, other} = db_insert(:user)
    %{community: community, post: post, owner: owner, actor: actor, other: other}
  end

  for {add, remove} <- [upvote: :undo_upvote, collect: :undo_collect] do
    test "原发生撤销和重新建立，#{add} 只展示新实例", ctx do
      add = unquote(add)
      remove = unquote(remove)
      first = change(ctx.post, ctx.actor, add)
      undo = change(ctx.post, ctx.actor, remove)
      second = change(ctx.post, ctx.actor, add)

      assert first.fact_ref == undo.fact_ref
      refute first.fact_ref == second.fact_ref

      assert {:ok, count} = InteractionDispatcher.dispatch()
      assert count >= 3
      assert Enum.all?([first, undo, second], &notification_task/1)

      {result, sample} =
        SqlCapture.capture("interaction-inbox", "renewal", fn -> Consumers.run(:notification) end)

      assert {:ok, [_ | _]} = result
      assert {:ok, []} = Consumers.run(:notification)

      assert {:ok, %{entries: [%{actor_count: 1, read_ref: ref}]}} =
               Messaging.inbox_page(ctx.owner.id, :notification, 10, nil)

      assert {:ok, %{unread_total_count: 1}} = Messaging.inbox_summary(ctx.owner.id)
      assert {:ok, %{affected_count: 1}} = Messaging.confirm_inbox(ctx.owner.id, ref)
      assert {:ok, _} = Messaging.confirm_inbox(ctx.owner.id, ref)
      assert {:ok, %{unread_total_count: 0}} = Messaging.inbox_summary(ctx.owner.id)
      assert {:ok, [%{unread: false}]} = NotificationStore.page(ctx.owner.id, 10)
      assert [%{occurrence_ref: current}] = current_facts(ctx.owner.id)
      assert current == second.fact_ref

      refute Repo.get_by(CommunitySubscriber,
               community_id: ctx.community.id,
               user_id: ctx.actor.id
             )

      refute Repo.get_by(Messaging.Model.Notice, article_id: ctx.post.id, user_id: ctx.owner.id)

      if System.get_env("MEH04_SOURCE_SQL") == "1" do
        IO.inspect({add, SqlCapture.counts(sample.queries), sample.elapsedUs}, label: "互动通知")
      end
    end
  end

  test "同秒撤销重建按原事实定序，旧任务晚到也不能撤销新通知", ctx do
    first = change(ctx.post, ctx.actor, :upvote)
    undo = change(ctx.post, ctx.actor, :undo_upvote)
    second = change(ctx.post, ctx.actor, :upvote)
    time = first.occurred_at

    Repo.update_all(from(e in InteractionEvent, where: e.id in ^[undo.id, second.id]),
      set: [occurred_at: time]
    )

    Repo.update_all(from(o in NoticeOrigin, where: o.fact_ref == ^first.fact_ref),
      set: [removed_at: time]
    )

    Repo.update_all(from(o in NoticeOrigin, where: o.fact_ref == ^second.fact_ref),
      set: [occurred_at: time]
    )

    assert {:ok, _} = InteractionDispatcher.dispatch()

    Repo.update_all(
      from(t in ConsumerTodo,
        where: t.event_id in ^[first.id, undo.id] and t.consumer == "notification"
      ),
      set: [available_at: DateTime.add(time, 3600)]
    )

    assert {:ok, [_ | _]} = Consumers.run(:notification)
    assert [%{occurrence_ref: active}] = current_facts(ctx.owner.id)
    assert active == second.fact_ref

    Repo.update_all(
      from(t in ConsumerTodo,
        where: t.event_id in ^[first.id, undo.id] and t.consumer == "notification"
      ),
      set: [available_at: time]
    )

    assert {:ok, [_ | _]} = Consumers.run(:notification)
    assert [%{occurrence_ref: ^active}] = current_facts(ctx.owner.id)
    assert {:ok, %{unread_total_count: 1}} = Messaging.inbox_summary(ctx.owner.id)
  end

  test "脱离后迟到撤销只保留终局，不补回身份", ctx do
    event = change(ctx.post, ctx.actor, :upvote)
    change(ctx.post, ctx.actor, :undo_upvote)
    assert {:ok, _} = Accounts.retire_interaction_identity(ctx.actor.id)
    deliver()

    assert %{actor_id: nil, recipient_id: nil, removed_at: removed, erased_at: erased} =
             Repo.get!(NoticeOrigin, event.fact_ref)

    assert removed
    assert erased
    assert [] = current_facts(ctx.owner.id)
  end

  test "两个演员同组，撤销即时使旧引用失效，剩余成员保持未读", ctx do
    first = change(ctx.post, ctx.actor, :upvote)
    second = change(ctx.post, ctx.other, :upvote)
    deliver()

    assert {:ok, %{entries: [%{actor_count: 2, read_ref: ref}]}} =
             Messaging.inbox_page(ctx.owner.id, :notification, 10, nil)

    change(ctx.post, ctx.actor, :undo_upvote)
    assert {:error, _} = Messaging.confirm_inbox(ctx.owner.id, ref)

    assert {:ok, %{entries: [%{actor_count: 1, read_ref: nil}]}} =
             Messaging.inbox_page(ctx.owner.id, :notification, 10, nil)

    deliver()

    assert {:ok, %{entries: [%{actor_count: 1, read_ref: current}]}} =
             Messaging.inbox_page(ctx.owner.id, :notification, 10, nil)

    assert {:ok, %{affected_count: 1}} = Messaging.confirm_inbox(ctx.owner.id, current)
    assert [%{occurrence_ref: active}] = current_facts(ctx.owner.id)
    assert active == second.fact_ref
    assert Repo.get!(NoticeOrigin, first.fact_ref).removed_at
    assert {:ok, %{unread_total_count: 0}} = Messaging.inbox_summary(ctx.owner.id)
  end

  test "同一物理绑定关闭并重新打开，旧互动不可复活", ctx do
    event = change(ctx.post, ctx.actor, :upvote)
    deliver()
    original = Repo.get!(NoticeOrigin, event.fact_ref)
    instance = Repo.get!(BindingInstance, original.scope_ref)
    binding = Repo.get!(ArticleBinding, instance.physical_binding_id)

    assert {:ok, %{entries: [%{read_ref: ref}]}} =
             Messaging.inbox_page(ctx.owner.id, :notification, 10, nil)

    assert {:ok, _} =
             Repo.transact_result(fn ->
               with {:ok, _} <-
                      BindingInstances.close_in_transaction(
                        [instance],
                        Ecto.UUID.generate(),
                        :unbind
                      ) do
                 BindingInstances.open_in_transaction(binding, Ecto.UUID.generate())
               end
             end)

    assert {:error, _} = Messaging.confirm_inbox(ctx.owner.id, ref)
    assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.owner.id, :notification, 10, nil)
    assert {:ok, %{unread_total_count: 0}} = Messaging.inbox_summary(ctx.owner.id)
  end

  test "已展现演员与迟到事件同时脱离，原终局保留", ctx do
    event = change(ctx.post, ctx.actor, :upvote)
    deliver()

    assert {:ok, %{entries: [%{read_ref: ref}]}} =
             Messaging.inbox_page(ctx.owner.id, :notification, 10, nil)

    assert {:ok, _} = Accounts.retire_interaction_identity(ctx.actor.id)

    assert %{actor_id: nil, recipient_id: nil, erased_at: time} =
             Repo.get!(NoticeOrigin, event.fact_ref)

    assert time
    assert {:error, _} = Messaging.confirm_inbox(ctx.owner.id, ref)
    assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.owner.id, :notification, 10, nil)
    assert {:ok, %{unread_total_count: 0}} = Messaging.inbox_summary(ctx.owner.id)
    assert [] = current_facts(ctx.owner.id)
  end

  test "原证明缺失不向本人返回条目或摘要", ctx do
    event = change(ctx.post, ctx.actor, :upvote)
    deliver()
    Repo.delete!(Repo.get!(NoticeOrigin, event.fact_ref))
    assert {:error, _} = Messaging.inbox_page(ctx.owner.id, :notification, 10, nil)
    assert {:error, _} = Messaging.inbox_summary(ctx.owner.id)
  end

  test "评论点赞仅送达评论作者，目标为原评论 ID", ctx do
    assert {:ok, comment} =
             CMS.Comments.create_comment(
               ctx.community,
               :post,
               ctx.post.inner_id,
               mock_comment(),
               ctx.other,
               Ecto.UUID.generate()
             )

    event = change(comment, ctx.actor, :upvote)
    deliver()

    assert %{target_type: :comment, stable_target_ref: ref} =
             Repo.get!(NoticeOrigin, event.fact_ref)

    assert ref == to_string(comment.id)
    assert [] = current_facts(ctx.owner.id)

    assert {:ok, %{entries: [%{id: display_id, actor_count: 1, read_ref: read}]}} =
             Messaging.inbox_page(ctx.other.id, :notification, 10, nil)

    assert {:ok, %{url: url}} = Messaging.inbox_detail(ctx.other.id, to_string(display_id))
    assert url == "/#{ctx.community.slug}/post/#{ctx.post.inner_id}#comment-#{comment.inner_id}"
    assert {:ok, %{affected_count: 1}} = Messaging.confirm_inbox(ctx.other.id, read)
  end

  test "无社区上下文收藏由真实 Gate 拒绝，不能直接降级为共享范围", ctx do
    assert {:error, %{reason: :scope_context_missing}} =
             Interactions.collect(%{ctx.post | community: nil}, ctx.actor, Ecto.UUID.generate())

    assert [] = current_facts(ctx.owner.id)
    refute Repo.exists?(from(o in NoticeOrigin, where: o.recipient_id == ^ctx.owner.id))
  end

  test "表情和真实点赞互不影响，旧表情任务只终止不投递", ctx do
    command = Ecto.UUID.generate()
    assert {:ok, _} = Interactions.emotion(ctx.post, :beer, ctx.actor, command)
    receipt = Repo.get_by!(CommandReceipt, command_id: command)
    event = Repo.get_by!(InteractionEvent, operation_ref: receipt.operation_ref)
    first = change(ctx.post, ctx.actor, :upvote)
    assert {:ok, _} = InteractionDispatcher.dispatch()
    refute notification_task(event)
    assert Repo.get_by(ConsumerTodo, event_id: event.id, consumer: "stats")
    assert notification_task(first)
    # 只构造遗留待办，其他事实均由真实命令产生。
    stats = Repo.get_by!(ConsumerTodo, event_id: event.id, consumer: "stats")

    old =
      stats
      |> Map.from_struct()
      |> Map.drop([:id, :__meta__])
      |> Map.put(:consumer, "notification")

    Repo.insert!(struct!(ConsumerTodo, old))
    assert {:ok, [_ | _]} = Consumers.run(:notification)
    assert %{status: :terminated} = notification_task(event)
    assert [%{occurrence_ref: ref}] = current_facts(ctx.owner.id)
    assert ref == first.fact_ref
    assert {:ok, %{unread_total_count: 1}} = Messaging.inbox_summary(ctx.owner.id)

    assert {:ok, _} = Interactions.undo_emotion(ctx.post, :beer, ctx.actor, Ecto.UUID.generate())
    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, []} = Consumers.run(:notification)
    assert [%{occurrence_ref: ^ref}] = current_facts(ctx.owner.id)
    assert {:ok, _} = Interactions.emotion(ctx.post, :beer, ctx.actor, Ecto.UUID.generate())
    change(ctx.post, ctx.actor, :undo_upvote)
    deliver()
    assert [] = current_facts(ctx.owner.id)
    assert {:ok, %{unread_total_count: 0}} = Messaging.inbox_summary(ctx.owner.id)
    assert %{viewer_has_upvoted: false} = Interactions.viewer_state(ctx.post, ctx.actor)
  end

  test "自操作不创建站内事实", ctx do
    event = change(ctx.post, ctx.owner, :upvote)
    deliver()
    refute Repo.get(NoticeOrigin, event.fact_ref)
    assert [] = current_facts(ctx.owner.id)
  end

  for size <- [1, 10] do
    test "同一原目标 #{size} 个演员，消费、授权扫描、摘要及标读", ctx do
      size = unquote(size)

      actors =
        for _ <- 1..size do
          {:ok, actor} = db_insert(:user)
          actor
        end

      events =
        Enum.map(actors, fn actor ->
          measured("add", size, fn -> change(ctx.post, actor, :upvote) end)
        end)

      assert {:ok, _} = measured("dispatch", size, &InteractionDispatcher.dispatch/0)
      assert {:ok, [_ | _]} = measured("consume", size, fn -> Consumers.run(:notification) end)
      assert Enum.all?(events, &(notification_task(&1).status == :done))

      assert {:ok, %{entries: [%{actor_count: ^size, read_ref: ref}]}} =
               measured("page", size, fn ->
                 Messaging.inbox_page(ctx.owner.id, :notification, 10, nil)
               end)

      assert {:ok, %{unread_total_count: 1}} =
               measured("summary", size, fn -> Messaging.inbox_summary(ctx.owner.id) end)

      assert {:ok, %{affected_count: 1}} =
               measured("confirm", size, fn -> Messaging.confirm_inbox(ctx.owner.id, ref) end)

      assert {:ok, %{unread_total_count: 0}} = Messaging.inbox_summary(ctx.owner.id)
    end
  end

  defp measured(entry, size, run) do
    if System.get_env("MEH04_SOURCE_SQL") == "1" do
      {value, sample} = SqlCapture.capture("interaction-inbox", entry, run)

      IO.inspect({entry, size, SqlCapture.counts(sample.queries), sample.elapsedUs},
        label: "MEH04"
      )

      value
    else
      run.()
    end
  end

  defp deliver do
    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count > 0
    assert {:ok, [_ | _]} = Consumers.run(:notification)
  end

  defp notification_task(event) do
    Repo.get_by(ConsumerTodo, event_id: event.id, consumer: "notification")
  end

  defp current_facts(recipient) do
    Repo.all(
      from(n in "notice_facts",
        where:
          n.recipient_id == ^recipient and n.occurrence_type == "interaction" and
            is_nil(n.withdrawn_at),
        select: map(n, [:occurrence_ref, :scope_type, :scope_ref])
      ),
      prefix: "messaging"
    )
  end

  defp change(post, actor, action) do
    command = Ecto.UUID.generate()
    assert {:ok, _} = apply(Interactions, action, [post, actor, command])

    receipt =
      Repo.get_by!(CommandReceipt, initiator_key: to_string(actor.id), command_id: command)

    Repo.get_by!(InteractionEvent, operation_ref: receipt.operation_ref)
  end
end
