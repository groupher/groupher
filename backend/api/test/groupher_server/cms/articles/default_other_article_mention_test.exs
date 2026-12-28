defmodule GroupherServer.Test.CMS.Articles.DefaultOtherArticleMentionTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{EventHub, Jobs, Messaging}
  alias CMS.DocTree.Commands.{BeginEdit, CreateWorkspaceNode, Enqueue, ReleaseQueue}
  alias CMS.DocTree.Publish.Queue
  alias CMS.Model.{Article, ArticlePublic, ArticleWorkingCopy, CommandReceipt}
  alias CMS.Model.Mentions.Receipt
  alias CMS.Outbox.Event

  for thread <- [:blog, :changelog] do
    test "默认 #{thread} 首次发布产生独立 publication 原证" do
      thread = unquote(thread)
      {community, _, attrs, actor} = mock_article(thread)
      recipient = recipient!()
      attrs = attrs |> Map.delete(:body) |> Map.put(:body_bag, body(recipient))
      command = Ecto.UUID.generate()

      assert {:ok, _} =
               CMS.Articles.create_and_publish_article(community, thread, attrs, actor,
                 command_id: command
               )

      assert_delivery(command, recipient, thread, :publication)
    end
  end

  test "Doc 公开队列首发和新编辑分别交付原发生" do
    {community, _, _, actor} = mock_article(:doc)
    first = recipient!()
    second = recipient!()
    tab = create_node(community, actor, %{type: :tab, title: "Mention checks"})

    group =
      create_node(community, actor, %{type: :group, title: "Group", parent_node_id: tab.node_id})

    page =
      create_node(community, actor, %{type: :page, title: "Page", parent_node_id: group.node_id})

    article = Repo.get!(Article, page.article_id)
    first_operation = release_doc(article, community, actor, body(first))
    first_fact = assert_delivery(first_operation, first, :doc, :publication)

    assert {:ok, %{entries: [%{read_ref: old_ref}]}} =
             Messaging.inbox_page(first.id, :mention, 10, nil)

    public = Repo.get!(ArticlePublic, article.id)

    assert {:ok, _} =
             BeginEdit.execute(
               community,
               article.id,
               public.snapshot_id,
               actor,
               Ecto.UUID.generate()
             )

    next_operation = release_doc(article, community, actor, body(second))
    second_fact = assert_delivery(next_operation, second, :doc, :edit)
    refute first_fact.occurrence_ref == second_fact.occurrence_ref
    assert Repo.get_by!(Receipt, instance_id: first_fact.instance_id).revoked_at
    op = Repo.get_by!(CommandReceipt, command_id: next_operation).operation_ref

    retraction =
      Repo.get_by!(EventHub.Model.Event,
        operation_ref: op,
        type: "article_publication_mention_retracted"
      )

    retraction_job =
      Repo.get_by!(Event, event: "article.inbox_delivery", resource_id: retraction.id)

    for _ <- 1..2 do
      assert {:ok, :pass} =
               Jobs.CMSMentionNotifier.perform(%Oban.Job{
                 args: %{"event_id" => retraction_job.id},
                 attempt: 1,
                 max_attempts: 5
               })
    end

    assert {:ok, %{entries: []}} = Messaging.inbox_page(first.id, :mention, 10, nil)
    assert {:error, _} = Messaging.confirm_inbox(first.id, old_ref)
  end

  defp create_node(community, actor, attrs) do
    assert {:ok, queue} = Queue.read(community)

    assert {:ok, node} =
             CreateWorkspaceNode.execute(
               community,
               queue.tree_lock_version,
               attrs,
               actor,
               Ecto.UUID.generate()
             )

    node
  end

  defp release_doc(article, community, actor, body) do
    work = Repo.get_by!(ArticleWorkingCopy, article_id: article.id, scope_type: :default)

    assert {:ok, saved} =
             CMS.Articles.save_working_copy(
               article,
               community,
               work.id,
               %{body_bag: body},
               work.revision,
               actor,
               Ecto.UUID.generate()
             )

    assert {:ok, queue} = Queue.read(community)

    assert {:ok, _} =
             Enqueue.execute(
               community,
               queue.queue_revision,
               [%{article_id: article.id, default_revision: saved.revision}],
               actor,
               Ecto.UUID.generate()
             )

    assert {:ok, queue} = Queue.read(community)
    command = Ecto.UUID.generate()
    assert {:ok, _} = ReleaseQueue.execute(community, queue.queue_revision, actor, command)
    command
  end

  defp recipient! do
    {:ok, recipient} = db_insert(:user)

    assert {:ok, _} =
             Messaging.update_direct_preferences(recipient, Ecto.UUID.generate(), %{
               enabled: true,
               generation: 0
             })

    recipient
  end

  defp body(user) do
    mock_body_bag(
      Jason.encode!([
        %{
          type: "p",
          id: "mention",
          children: [
            %{type: "mention", key: "user:#{user.login}", children: [%{text: user.login}]}
          ]
        }
      ])
    )
  end

  defp assert_delivery(command, recipient, thread, type) do
    operation = Repo.get_by!(CommandReceipt, command_id: command).operation_ref
    events = Repo.all_by(Event, operation_ref: operation)
    refute Enum.any?(events, &(&1.event == "mention.notify"))

    expected =
      if type == :publication,
        do: "article_publication_mention_recorded",
        else: "article_edit_mention_recorded"

    origin = Repo.get_by!(EventHub.Model.Event, operation_ref: operation, type: expected)
    assert origin.payload["recipient_id"] == recipient.id
    assert origin.payload["thread"] == Atom.to_string(thread)
    receipt = Repo.get_by!(Receipt, instance_id: origin.payload["instance_ref"])
    assert receipt.occurrence_type == type
    assert receipt.occurrence_ref == origin.payload["occurrence_ref"]

    assert job =
             Enum.find(
               events,
               &(&1.event == "article.inbox_delivery" and &1.resource_id == origin.id)
             )

    for _ <- 1..2 do
      assert {:ok, :pass} =
               Jobs.CMSMentionNotifier.perform(%Oban.Job{
                 args: %{"event_id" => job.id},
                 attempt: 1,
                 max_attempts: 5
               })
    end

    assert {:ok, %{entries: [%{read_ref: ref}]}} =
             Messaging.inbox_page(recipient.id, :mention, 10, nil)

    {:ok, other} = db_insert(:user)
    assert {:ok, %{entries: []}} = Messaging.inbox_page(other.id, :mention, 10, nil)
    assert {:error, _} = Messaging.confirm_inbox(other.id, ref)

    receipt
  end
end
