defmodule GroupherServer.Test.Mutation.ArticleCommentNotice do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, EventHub, Jobs, Messaging, Performance}
  alias CMS.Model.{BindingInstance, CommandReceipt}
  alias CMS.Outbox.Event, as: OutboxEvent
  alias Performance.SqlCapture

  for thread <- [:blog, :changelog] do
    test "GraphQL #{thread} 创建、回复、编辑分别投递原提及，重放不新增" do
      thread = unquote(thread)
      {community, article, _, _} = mock_article(thread)
      {:ok, actor} = db_insert(:user)
      {:ok, mentioned} = db_insert(:user)
      {:ok, added_by_edit} = db_insert(:user)
      {:ok, disabled} = db_insert(:user)
      enable(mentioned)
      enable(added_by_edit)
      conn = simu_conn(:user, actor)

      {parent, first} =
        mutate(conn, :create_comment, article, %{
          article: article_path(community, article, thread),
          body: body([mentioned, disabled])
        })

      isolate_old_payload(parent, article, community, first, mentioned)

      {reply, second} =
        mutate(conn, :reply_comment, article, %{
          comment: comment_path(community, article, thread, parent),
          body: body([mentioned])
        })

      {updated, edit} =
        mutate(conn, :update_comment, article, %{
          comment: comment_path(community, article, thread, parent),
          body: body([mentioned, added_by_edit])
        })

      assert updated.id == parent.id
      assert reply.reply_to_comment_id == parent.id
      first_event = delivery(first, parent, article, community, mentioned)
      delivery(first, parent, article, community, disabled)
      reply_event = delivery(second, reply, article, community, mentioned)
      edit_event = delivery(edit, parent, article, community, added_by_edit)
      assert first_event["occurrence_ref"] == Integer.to_string(parent.id)
      assert reply_event["occurrence_ref"] == Integer.to_string(reply.id)
      assert {:ok, _} = Ecto.UUID.cast(edit_event["occurrence_ref"])

      assert length(
               Enum.uniq(Enum.map([first_event, reply_event, edit_event], & &1["relation_ref"]))
             ) == 3

      {page, sql} =
        SqlCapture.capture("comment-notice", Atom.to_string(thread), fn ->
          Messaging.inbox_page(mentioned.id, :mention, 10, nil)
        end)

      assert {:ok, %{entries: [_, _]}} = page

      IO.inspect({SqlCapture.counts(sql.queries)["select-count"], sql.elapsedUs},
        label: "#{thread} Inbox SQL"
      )

      assert {:ok, %{entries: [_]}} = Messaging.inbox_page(added_by_edit.id, :mention, 10, nil)
      assert {:ok, %{entries: []}} = Messaging.inbox_page(actor.id, :mention, 10, nil)
      assert {:ok, %{entries: []}} = Messaging.inbox_page(disabled.id, :mention, 10, nil)

      review_page(article, "community:#{community.id}", community.id)
      review_page(article, "platform", nil)

      assert {:ok, _} = CMS.Comments.delete_comment(parent, actor, Ecto.UUID.generate())
      assert {:ok, %{entries: [_]}} = Messaging.inbox_page(mentioned.id, :mention, 10, nil)
      assert {:ok, %{entries: []}} = Messaging.inbox_page(added_by_edit.id, :mention, 10, nil)
    end
  end

  defp enable(user) do
    assert {:ok, _} =
             Messaging.update_direct_preferences(user, Ecto.UUID.generate(), %{
               enabled: true,
               generation: 0
             })
  end

  defp body(users) do
    mentions =
      Enum.map(users, fn user ->
        %{type: "mention", key: "user:#{user.login}", value: user.login, children: [%{text: ""}]}
      end)

    mock_body_bag(
      Jason.encode!([%{type: "p", id: "origin", children: [%{text: "Hello "} | mentions]}])
    )
  end

  defp mutate(conn, type, article, args) do
    id = Ecto.UUID.generate()
    args = Map.put(args, :commandId, id)
    result = gq_mutation(conn, S.Comment.m(type), args)
    assert %{"comment" => %{"innerId" => inner_id}} = result
    replay = gq_mutation(conn, S.Comment.m(type), args)
    assert %{"comment" => %{"innerId" => ^inner_id}} = replay
    comment = Repo.get_by!(Comment, article_id: article.id, inner_id: inner_id)
    {comment, Repo.get_by!(CommandReceipt, command_id: id).operation_ref}
  end

  defp delivery(op, comment, article, community, recipient) do
    event = origin!(op, recipient)
    assert event.payload["source_thread"] == Atom.to_string(article.thread)
    assert event.payload["recipient_id"] == recipient.id
    assert event.payload["comment_id"] == comment.id
    assert event.payload["article_ref"] == article.id
    scope = Repo.get!(BindingInstance, event.payload["scope_ref"])
    assert scope.community_id == community.id
    assert scope.closed_at == nil
    assert scope.physical_binding_id == event.payload["physical_binding_id"]
    refute Repo.get_by(OutboxEvent, event: "mention.notify", operation_ref: op)

    job =
      Repo.get_by!(OutboxEvent,
        event: "comment.inbox_delivery",
        resource_id: event.id,
        operation_ref: op
      )

    assert job.data["origin_ref"] == event.id

    for _ <- 1..2, do: assert({:ok, :pass} = deliver(job))

    event.payload
  end

  defp review_page(article, scope_key, community_id) do
    operation = Ecto.UUID.generate()

    assert {:ok, _} =
             Repo.transact_result(fn ->
               CMS.Comments.NoticeFact.finish_review(
                 %{target: article, scope_key: scope_key},
                 operation
               )
             end)

    page =
      Repo.get_by!(EventHub.Model.Event,
        type: "post_comment_review_page",
        operation_ref: operation
      )

    assert page.payload["article_ref"] == article.id
    assert page.payload["community_id"] == community_id
    job = Repo.get_by!(OutboxEvent, event: "comment.inbox_delivery", resource_id: page.id)
    assert {:ok, :pass} = deliver(job)
  end

  defp origin!(op, recipient) do
    events = Repo.all_by(EventHub.Model.Event, type: "post_comment_noticed", operation_ref: op)

    assert %EventHub.Model.Event{} =
             event = Enum.find(events, &(&1.payload["recipient_id"] == recipient.id))

    event
  end

  defp isolate_old_payload(comment, article, community, operation, recipient) do
    origin = origin!(operation, recipient)

    assert {:ok, old} =
             Repo.transact_result(fn ->
               CMS.Mentions.Effects.enqueue(
                 %{
                   "source_type" => "comment",
                   "source_ref" => comment.id,
                   "binding_id" => origin.payload["physical_binding_id"],
                   "community_id" => community.id,
                   "binding_ref" => origin.payload["scope_ref"],
                   "selection_ref" => origin.payload["selection_ref"],
                   "body_hash" => origin.payload["body_hash"],
                   "instance_ids" => [origin.payload["relation_ref"]]
                 },
                 Ecto.UUID.generate()
               )
             end)

    assert origin.payload["article_ref"] == article.id
    assert {:cancel, :mention_origin_unverified} = deliver(old)
    assert {:ok, %{entries: []}} = Messaging.inbox_page(recipient.id, :mention, 10, nil)
  end

  defp deliver(job) do
    Jobs.CMSMentionNotifier.perform(%Oban.Job{
      args: %{"event_id" => job.id},
      attempt: 1,
      max_attempts: 5
    })
  end
end
