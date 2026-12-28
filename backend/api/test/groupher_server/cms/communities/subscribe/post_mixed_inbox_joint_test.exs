defmodule GroupherServer.Test.Subs.PostMixedInboxJoint do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, EventHub, Messaging, Passport, Repo, Subs}
  alias CMS.Articles.PostPublicationJoint
  alias CMS.Comments.NoticeFact
  alias CMS.Model.{CommandReceipt, PostPublication}
  alias EventHub.Model.{Event, WorkItem}
  alias EventHub.{Runner, WorkItems}
  alias Subs.Commands.UpdatePost

  setup do
    for key <- [
          :subs_community_commands,
          :post_publication_joint,
          :post_comment_joint,
          :post_resource_joint,
          :direct_preferences
        ] do
      old = Application.fetch_env(:groupher_server, key)
      Application.put_env(:groupher_server, key, true)

      on_exit(fn ->
        case old do
          {:ok, value} -> Application.put_env(:groupher_server, key, value)
          :error -> Application.delete_env(:groupher_server, key)
        end
      end)
    end

    {:ok, author} = db_insert(:user)
    {:ok, reader} = db_insert(:user)
    {:ok, actor} = db_insert(:user)

    for user <- [author, reader] do
      assert {:ok, _} =
               Messaging.update_direct_preferences(user, Ecto.UUID.generate(), %{
                 enabled: true,
                 generation: 0
               })
    end

    {:ok, site} = mock_community(author)
    attrs = mock_attrs(:post, %{community_id: site.id, author: %{user: author}})

    assert {:ok, post} =
             create_published_article(site, :post, attrs, author,
               command_id: Ecto.UUID.generate()
             )

    fact = Repo.get_by!(PostPublication, target_ref: post.id)
    %{site: site, author: author, reader: reader, actor: actor, post: post, fact: fact}
  end

  test "同版 Post 回复和新评论分别合并原理由，退订及撤下提及保留已读回复", f do
    rule = choose(f, f.reader)
    parent_command = Ecto.UUID.generate()

    assert {:ok, parent} =
             CMS.Comments.create_comment(
               f.site,
               :post,
               article_inner_id(f.post, f.site),
               mock_comment("parent"),
               f.reader,
               parent_command
             )

    reply_command = Ecto.UUID.generate()

    assert {:ok, reply} =
             CMS.Comments.reply_comment(parent, mention(f.reader), f.actor, reply_command)

    {top, top_scan} = create(f, mention(f.reader))
    reply_operation = operation(reply_command)
    reply_direct = direct(f, reply_operation)
    top_direct = direct(f, top_scan.operation_ref)

    refute Repo.get_by(Event,
             type: "subs_post_resource_scan",
             operation_ref: reply_operation
           )

    assert reply_direct.payload["target_ref"] == parent.id
    consume(reply_direct, NoticeFact.registry!(), :post_comment_notice)

    resource_registry = Subs.ResourceEvents.registry!()
    consume(top_scan, resource_registry, :isolated_subs_resource)
    match = Repo.get_by!(Event, type: "subs_post_resource_matched", causation_id: top_scan.id)
    consume(match, resource_registry, :isolated_subs_resource)
    consume(top_direct, NoticeFact.registry!(), :post_comment_notice)

    assert reasons(reply, f.reader) == ["mention", "reply"]
    assert reasons(top, f.reader) == ["mention", "subscription"]
    assert {:ok, %{entries: entries}} = Messaging.inbox_page(f.reader.id, :mention, 10, nil)
    assert length(entries) == 2
    ids = Map.new(entries, &{&1.id, &1.read_ref})
    reply_id = message_id(reply, f.reader)
    top_id = message_id(top, f.reader)
    assert Map.has_key?(ids, top_id)
    assert {:error, _} = Messaging.confirm_inbox(f.actor.id, ids[reply_id])
    assert {:ok, %{affected_count: 1}} = Messaging.confirm_inbox(f.reader.id, ids[reply_id])
    assert {:ok, %{affected_count: 1}} = Messaging.confirm_inbox(f.reader.id, ids[top_id])

    revoke(f, f.reader, rule)
    assert reasons(reply, f.reader) == ["mention", "reply"]
    assert reasons(top, f.reader) == ["mention"]

    for {comment, original} <- [{reply, reply_direct}, {top, top_direct}] do
      command = Ecto.UUID.generate()

      assert {:ok, _} =
               CMS.Comments.update_comment(
                 comment,
                 mock_comment("without mention"),
                 1,
                 f.actor,
                 command
               )

      change =
        Repo.get_by!(Event,
          type: "post_comment_notice_rechecked",
          operation_ref: operation(command),
          causation_id: original.id
        )

      consume(change, NoticeFact.registry!(), :post_comment_notice)
      assert {:ok, _} = EventHub.handoff(NoticeFact.registry!(), original.id, %{})
    end

    assert {:ok, %{entries: []}} = Messaging.inbox_page(f.reader.id, :mention, 10, nil)

    assert {:ok, %{entries: entries}} = Messaging.inbox_page(f.reader.id, :notification, 10, nil)
    assert Enum.any?(entries, &(&1.id == reply_id and &1.read))
    assert {:ok, %{unread_total_count: 0}} = Messaging.inbox_summary(f.reader.id)
    assert {:ok, %{entries: []}} = Messaging.inbox_page(f.actor.id, :mention, 10, nil)

    {:ok, reviewer} = db_insert(:user)

    %Passport.Model.GlobalPassport{}
    |> Passport.Model.GlobalPassport.changeset(%{
      user_id: reviewer.id,
      permissions: %{"review.platform.decide" => true}
    })
    |> Repo.insert!()

    for action <- [:reject, :approve] do
      assert {:ok, _} =
               CMS.decide_review_target(
                 "comment:#{parent.id}",
                 "platform",
                 action,
                 reviewer,
                 Ecto.UUID.generate()
               )

      page = Messaging.inbox_page(f.reader.id, :notification, 10, nil)

      case {action, page} do
        {:reject, {:error, %{reason: :inbox_unavailable}}} ->
          :ok

        {:reject, {:ok, %{entries: items}}} ->
          refute Enum.any?(items, &(&1.id == reply_id))

        {:approve, {:ok, %{entries: items}}} ->
          assert Enum.any?(items, &(&1.id == reply_id and &1.read))
      end
    end

    assert_stale_match_rejected(top, f.reader)
  end

  defp assert_stale_match_rejected(comment, user) do
    ref = Integer.to_string(comment.id)

    notice_id =
      Repo.one!(
        from(n in "notice_facts",
          where: n.recipient_id == ^user.id and n.occurrence_ref == ^ref,
          select: n.id
        ),
        prefix: "messaging"
      )

    assert {1, _} =
             Repo.update_all(
               from(r in "notice_reasons",
                 where: r.notice_id == ^notice_id and r.type == "subscription"
               ),
               [inc: [inbox_generation: 1]],
               prefix: "messaging"
             )

    assert {:error, :unavailable} =
             Repo.transact_result(fn ->
               authorize = Messaging.NotificationAccess.scoped_authorizer(user.id)
               authorize.(:facts, [notice_id])
             end)
  end

  defp mention(user) do
    node = %{
      "type" => "mention",
      "key" => "user:#{user.login}",
      "children" => [%{"text" => user.login}]
    }

    mock_body_bag(Jason.encode!([%{"type" => "p", "children" => [node]}]))
  end

  defp operation(command), do: Repo.get_by!(CommandReceipt, command_id: command).operation_ref

  defp direct(f, operation) do
    Repo.get_by!(Event,
      type: "post_comment_noticed",
      operation_ref: operation,
      suboperation_ref: "#{f.fact.scope_ref}:#{f.reader.id}"
    )
  end

  defp message_id(comment, recipient) do
    ref = Integer.to_string(comment.id)

    Repo.one!(
      from(n in "notice_facts",
        join: m in "message_members",
        on: m.notice_id == n.id and m.active,
        where: n.recipient_id == ^recipient.id and n.occurrence_ref == ^ref,
        select: m.message_id
      ),
      prefix: "messaging"
    )
  end

  defp choose(f, user) do
    assert {:ok, %{current: current}} =
             UpdatePost.execute(f.post, user, Ecto.UUID.generate(), %{
               action: :select,
               scope_ref: f.fact.scope_ref,
               option: :post_comment,
               subscription_id: 0,
               revision: 0
             })

    current
  end

  defp create(f, body) do
    command = Ecto.UUID.generate()

    create = fn ->
      CMS.Comments.create_comment(
        f.site,
        :post,
        article_inner_id(f.post, f.site),
        body,
        f.actor,
        command
      )
    end

    assert {:ok, comment} = create.()
    assert {:ok, %{id: id}} = create.()
    assert id == comment.id
    receipt = Repo.get_by!(CommandReceipt, command_id: command)

    opened =
      Repo.get_by!(Event, type: "post_comment_opened", operation_ref: receipt.operation_ref)

    source = Repo.get_by!(Event, type: "subs_post_resource_scan", causation_id: opened.id)
    {comment, source}
  end

  defp revoke(f, user, current) do
    command = Ecto.UUID.generate()

    assert {:ok, _} =
             UpdatePost.execute(f.post, user, command, %{
               action: :cancel,
               scope_ref: f.fact.scope_ref,
               option: :post_comment,
               subscription_id: current.subscription_id,
               revision: current.revision
             })

    recheck(command)
  end

  defp recheck(command) do
    receipt = Repo.get_by!(CommandReceipt, command_id: command)

    root =
      Repo.get_by!(Event, type: "subs_match_recheck_scope", operation_ref: receipt.operation_ref)

    registry = PostPublicationJoint.registry!()
    consume(root, registry, :isolated_subs_recheck)

    for event <- Repo.all(from(e in Event, where: e.causation_id == ^root.id)) do
      consume(event, registry, :isolated_subs_recheck)
    end
  end

  defp consume(event, registry, listener) do
    assert {:ok, _} = EventHub.handoff(registry, event.id, %{})
    work = Repo.get_by!(WorkItem, event_id: event.id, listener_key: Atom.to_string(listener))
    assert {:ok, claim} = WorkItems.claim(work.id)
    assert {:ok, [%{status: :completed}]} = Runner.run(registry, listener, [claim])
  end

  defp reasons(comment, user) do
    Repo.all(
      from(n in "notice_facts",
        join: r in "notice_reasons",
        on: r.notice_id == n.id,
        where: n.recipient_id == ^user.id and n.occurrence_ref == ^Integer.to_string(comment.id),
        where: not is_nil(r.confirmed_at) and is_nil(r.revoked_at),
        order_by: r.type,
        select: r.type
      ),
      prefix: "messaging"
    )
  end
end
