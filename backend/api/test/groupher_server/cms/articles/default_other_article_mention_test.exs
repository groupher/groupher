defmodule GroupherServer.Test.CMS.Articles.DefaultOtherArticleMentionTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{EventHub, Jobs, Messaging}
  alias CMS.DocTree.Commands.{BeginEdit, CreateWorkspaceNode, Enqueue, ReleaseQueue}
  alias CMS.DocTree.Publish.Queue
  alias CMS.Model.{Article, ArticlePublic, ArticleWorkingCopy, CommandReceipt}
  alias CMS.Model.Mentions.Receipt
  alias CMS.Outbox.Event

  test "受控发布只登记正式监听，重复交接不重复投递" do
    key = :event_hub_live_scopes
    previous = Application.fetch_env!(:groupher_server, key)

    on_exit(fn ->
      Application.put_env(:groupher_server, key, previous)
      EventHub.install_registry!()
    end)

    Application.put_env(:groupher_server, key, [:direct_mentions])
    registry = EventHub.install_registry!()
    {community, _, attrs, actor} = mock_article(:blog)
    recipient = recipient!()
    attrs = attrs |> Map.delete(:body) |> Map.put(:body_bag, body(recipient))
    command = Ecto.UUID.generate()

    assert {:ok, _} =
             CMS.Articles.create_and_publish_article(community, :blog, attrs, actor,
               command_id: command
             )

    operation = Repo.get_by!(CommandReceipt, command_id: command).operation_ref

    origin =
      Repo.get_by!(EventHub.Model.Event,
        operation_ref: operation,
        type: "article_publication_mention_recorded"
      )

    refute Repo.get_by(Event, operation_ref: operation, event: "article.inbox_delivery")
    assert {:ok, evidence} = EventHub.handoff(registry, origin.id, %{})
    assert {:ok, ^evidence} = EventHub.handoff(registry, origin.id, %{})

    assert {:ok, [%{status: :completed}]} =
             EventHub.consume(registry, :article_edit_mention, 0, 1)

    assert {:ok, []} = EventHub.consume(registry, :article_edit_mention, 0, 1)
    assert {:ok, %{entries: [_]}} = Messaging.inbox_page(recipient.id, :mention, 10, nil)
  end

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

  test "真实 Blog 自动审核解除认领原等待提及" do
    {community, _, attrs, actor} = mock_article(:blog)
    recipient = recipient!()

    assert {:ok, %{community: config}} =
             GroupherServer.ReviewBot.configs_for_target(community.id, :article)

    config
    |> GroupherServer.ReviewBot.Model.ReviewBotConfig.changeset(%{
      review_mode: :ai_first,
      version: config.version + 1
    })
    |> Repo.update!()

    {article, command} = publish_blog(community, attrs, actor, recipient)
    operation = Repo.get_by!(CommandReceipt, command_id: command).operation_ref

    assert Repo.get_by!(EventHub.Model.Event,
             operation_ref: operation,
             type: "article_publication_mention_waiting"
           )

    refute Repo.get_by(Event, operation_ref: operation, event: "article.inbox_delivery")

    hold =
      Repo.get_by!(CMS.Model.ArticleReviewBlock,
        article_id: article.id,
        community_id: community.id,
        type: :ai_review_hold
      )

    assert {:ok, _} =
             Repo.transact_result(fn ->
               CMS.Review.Requests.claim_in_transaction(hold.artiment_review_id)
             end)

    assert {:ok, _} =
             CMS.Review.apply_result_internal(hold.artiment_review_id, %{"status" => "clear"})

    assert_delivery(command, recipient, :blog, :publication)
  end

  test "Blog 首发详情按原公开定位生成链接，拒绝跨号" do
    {community, _, attrs, actor} = mock_article(:blog)
    recipient = recipient!()
    {_, command} = publish_blog(community, attrs, actor, recipient)
    assert_delivery(command, recipient, :blog, :publication)
    assert {:ok, %{entries: [%{id: id}]}} = Messaging.inbox_page(recipient.id, :mention, 10, nil)
    assert {:ok, %{url: url}} = Messaging.InboxDetail.read(recipient.id, to_string(id))
    assert String.starts_with?(url, "/#{community.slug}/blog/")
    assert {:error, _} = Messaging.InboxDetail.read(actor.id, to_string(id))
  end

  test "Blog 绑定回收和恢复刷新原站内扫描与已读" do
    {community, _, attrs, actor} = mock_article(:blog)
    recipient = recipient!()
    {article, command} = publish_blog(community, attrs, actor, recipient)
    assert_delivery(command, recipient, :blog, :publication)

    assert {:ok, %{entries: [%{id: id, read_ref: ref}]}} =
             Messaging.inbox_page(recipient.id, :mention, 10, nil)

    assert {:ok, %{affected_count: 1}} = Messaging.confirm_inbox(recipient.id, ref)

    assert {:ok, %{entries: [%{id: ^id, read: true}]}} =
             Messaging.inbox_page(recipient.id, :mention, 10, nil)

    assert {:ok, item} =
             CMS.hide_community_trash(
               community.slug,
               :blog,
               article.id,
               actor,
               Ecto.UUID.generate()
             )

    assert {:ok, %{entries: []}} = Messaging.inbox_page(recipient.id, :mention, 10, nil)
    assert {:error, _} = Messaging.InboxDetail.read(recipient.id, to_string(id))
    assert {:error, _} = Messaging.confirm_inbox(recipient.id, ref)

    assert {:ok, _} =
             CMS.restore_community_trash(
               community.slug,
               :blog,
               article.id,
               item.id,
               item.record_revision,
               actor,
               Ecto.UUID.generate()
             )

    assert {:ok, %{entries: [%{id: ^id, read: true}]}} =
             Messaging.inbox_page(recipient.id, :mention, 10, nil)
  end

  defp publish_blog(community, attrs, actor, recipient) do
    attrs = attrs |> Map.delete(:body) |> Map.put(:body_bag, body(recipient))
    command = Ecto.UUID.generate()

    assert {:ok, %{article: article}} =
             CMS.Articles.create_and_publish_article(community, :blog, attrs, actor,
               command_id: command
             )

    {article, command}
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
