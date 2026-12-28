defmodule GroupherServer.Test.Query.Accounts.TopicInboxJointTest do
  @moduledoc "真实发布与话题命令经过原事件进入统一站内。"
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, EventHub, Subs}
  alias CMS.Model.CommandReceipt
  alias Subs.TopicInbox

  @list """
  query PagedNotifications($pagi: PagiInput!) {
    pagedNotifications(pagi: $pagi) { entries { id read readRef } }
  }
  """
  @summary """
  query ViewerMailbox { me { mailbox { unreadTotalCount } } }
  """
  @mark """
  mutation MarkRead($reference: String!) {
    markRead(reference: $reference) { state affectedCount }
  }
  """

  setup do
    for key <- [:subs_community_commands, :isolated_topic_commands, :post_publication_joint] do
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
    {:ok, recipient} = db_insert(:user)
    {:ok, other} = db_insert(:user)
    {:ok, site} = mock_community(author)
    %{author: author, recipient: recipient, other: other, site: site}
  end

  test "原话题交接进入本人列表和摘要，读后退订保留历史", f do
    exercise(f, false)
  end

  test "同一原 P1 经 Gate 隐藏再恢复后，原已读行重新可见", f do
    exercise(f, true)
  end

  defp exercise(f, restore?) do
    query = %{
      "version" => 1,
      "communities" => [f.site.ref],
      "sources" => [
        %{
          "resource" => "artiment",
          "filter" => %{"field" => "title", "op" => "prefix", "value" => "Topic"}
        }
      ]
    }

    request = %{action: :select, subscription_id: 0, revision: 0, condition_id: 0, query: query}

    assert {:ok, %{current: [rule]}} =
             Subs.update_topic(f.site, f.recipient, Ecto.UUID.generate(), request)

    command = Ecto.UUID.generate()
    attrs = mock_attrs(:post, %{community_id: f.site.id, author: %{user: f.author}})
    attrs = Map.put(attrs, :title, "Topic inbox evidence")

    assert {:ok, _} =
             create_published_article(f.site, :post, attrs, f.author, command_id: command)

    receipt = Repo.get_by!(CommandReceipt, command_id: command)

    root =
      Repo.get_by!(EventHub.Model.Event,
        type: "post_first_visible",
        operation_ref: receipt.operation_ref
      )

    registry = TopicInbox.registry!()

    assert {:ok, %{claims: claims, next: nil}} =
             EventHub.transact(fn ->
               Subs.claim_topic_page_in_transaction(registry, root.id, 0)
             end)

    match = Map.fetch!(claims, rule.condition_id)

    event =
      Repo.get_by!(EventHub.Model.Event,
        type: "subs_post_topic_matched",
        suboperation_ref: match.match_ref
      )

    assert {:ok, _} = EventHub.handoff(registry, event.id, %{})

    assert {:ok, [%{status: :completed}]} =
             EventHub.consume(registry, :isolated_topic_inbox, 0, 1)

    conn = simu_conn(:user, f.recipient)
    other = simu_conn(:user, f.other)
    args = %{pagi: %{cursor: %{first: 10}}}
    assert %{"mailbox" => %{"unreadTotalCount" => 1}} = gq_query(conn, @summary)
    assert %{"entries" => []} = gq_query(other, @list, args)

    assert %{"entries" => [%{"id" => display, "read" => false, "readRef" => reference}]} =
             gq_query(conn, @list, args)

    assert %{"affectedCount" => 1} = gq_mutation(conn, @mark, %{reference: reference})
    assert %{"mailbox" => %{"unreadTotalCount" => 0}} = gq_query(conn, @summary)

    if restore? do
      article = Repo.get!(CMS.Model.Article, match.target_ref)
      assert {:ok, item} = CMS.Articles.trash(article, f.author, community: f.site)
      assert %{"entries" => []} = gq_query(conn, @list, args)

      assert {:ok, _} =
               CMS.Articles.restore_trashed_receipt(item.hash_id, f.author,
                 command_id: Ecto.UUID.generate(),
                 community_id: f.site.id,
                 thread: :post
               )

      original = Repo.get!(CMS.Model.PostPublication, match.occurrence_ref)
      assert original.scope_ref == match.scope_ref and original.target_ref == match.target_ref
      assert is_nil(Repo.get!(CMS.Model.BindingInstance, match.scope_ref).closed_at)

      assert {:ok, :eligible} =
               EventHub.transact(fn -> Subs.verify_topic_in_transaction(registry, event.id) end)

      assert %{"entries" => [%{"id" => ^display, "read" => true}]} = gq_query(conn, @list, args)
    end

    cancel = %{
      action: :cancel,
      subscription_id: rule.subscription_id,
      revision: rule.revision,
      condition_id: rule.condition_id,
      query: nil
    }

    command = Ecto.UUID.generate()
    assert {:ok, %{current: []}} = Subs.update_topic(f.site, f.recipient, command, cancel)
    receipt = Repo.get_by!(CommandReceipt, command_id: command)

    changed =
      Repo.get_by!(EventHub.Model.Event,
        type: "subs_post_topic_choice_changed",
        operation_ref: receipt.operation_ref
      )

    event_id = event.id

    assert {:ok, _} =
             EventHub.transact(fn ->
               with {:ok, %{items: [%{event_id: ^event_id}], next: nil}} <-
                      Subs.topic_recheck_page_in_transaction(registry, changed.id, nil) do
                 TopicInbox.reconcile_in_transaction(registry, event_id)
               end
             end)

    assert %{"entries" => [%{"id" => ^display, "read" => true}]} = gq_query(conn, @list, args)
  end
end
