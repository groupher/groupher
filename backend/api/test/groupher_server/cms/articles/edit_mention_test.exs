defmodule GroupherServer.Test.CMS.Articles.EditMentionTest do
  @moduledoc "验证真实文章编辑的独立原发生、连续提及和当前授权。"
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{EventHub, Messaging, Performance}
  alias CMS.Articles.EditMention
  alias CMS.Model.{Article, ArticlePublic, ArticleWorkingCopy}
  alias CMS.Model.Mentions.Receipt
  alias EventHub.Model.{Event, WorkItem}
  alias Performance.SqlCapture

  @mentions """
  query PagedMentions($pagi: PagiInput!) {
    pagedMentions(pagi: $pagi) { entries { id read readRef } pending continuation }
  }
  """
  @summary """
  query ViewerMailbox {
    me { mailbox { unreadTotalCount unreadMentionsCount unreadNotificationsCount } }
  }
  """
  @mark """
  mutation MarkRead($reference: String!) {
    markRead(reference: $reference) { affectedCount }
  }
  """
  @all """
  mutation MarkReadAll($operation: String!) {
    markReadAll(operationRef: $operation, type: MENTION) { affectedCount }
  }
  """

  setup do
    registry = EditMention.registry!()

    settings = [
      article_edit_mention_joint: true,
      direct_preferences: true,
      event_hub_signals: false,
      event_hub_test_assemblies: [EventHub.registry!().event_names, registry.event_names]
    ]

    for {key, value} <- settings do
      previous = Application.fetch_env(:groupher_server, key)
      Application.put_env(:groupher_server, key, value)

      on_exit(fn ->
        case previous do
          {:ok, value} -> Application.put_env(:groupher_server, key, value)
          :error -> Application.delete_env(:groupher_server, key)
        end
      end)
    end

    {:ok, registry: registry}
  end

  for thread <- [:post, :blog, :changelog] do
    test "#{thread} 的编辑只认领新 R，撤销和重加不复用原发生", ctx do
      {community, view, _, editor} = mock_article(unquote(thread))
      article = Repo.get!(Article, view.id)
      {:ok, recipient} = db_insert(:user)

      assert {:ok, _} =
               Messaging.update_direct_preferences(recipient, Ecto.UUID.generate(), %{
                 enabled: true,
                 generation: 0
               })

      body = mention_body(recipient)

      assert {:ok, _} = publish(article, community, editor, body)
      first = origin(article)
      assert first.payload["actor_id"] == editor.id
      assert first.payload["generation"] == 1
      assert first.payload["occurrence_ref"] == first.operation_ref
      receipt = Repo.get_by!(Receipt, instance_id: first.suboperation_ref)
      assert receipt.occurrence_type == :edit

      assert {:ok, _} = publish(article, community, editor, body)
      assert origin(article).id == first.id
      assert :completed = consume(ctx.registry, first)
      assert {:ok, %{mention: 1}} = Messaging.NotificationRead.summary(recipient.id)

      assert {:ok, %{entries: [%{id: _, read_ref: _}]}} =
               Messaging.inbox_page(recipient.id, :mention, 10, nil)

      conn = simu_conn(:user, recipient)
      cursor = %{pagi: %{cursor: %{first: 10}}}

      assert %{
               "entries" => [%{"id" => display, "read" => false, "readRef" => ref}],
               "pending" => false,
               "continuation" => nil
             } = gq_query(conn, @mentions, cursor)

      assert %{
               "mailbox" => %{
                 "unreadTotalCount" => 1,
                 "unreadMentionsCount" => 1,
                 "unreadNotificationsCount" => 0
               }
             } = gq_query(conn, @summary)

      assert {:ok, %{title: title, url: url}} =
               Messaging.inbox_detail(recipient.id, display)

      assert is_binary(title) and is_binary(url)
      assert {:error, _} = Messaging.inbox_detail(editor.id, display)
      assert %{"affectedCount" => 1} = gq_mutation(conn, @mark, %{reference: ref})

      assert %{"entries" => [%{"id" => ^display, "read" => true}]} =
               gq_query(conn, @mentions, cursor)

      row = %{
        notice_id: 1,
        actor_id: editor.id,
        occurred_at: first.occurred_at,
        scope: {"binding", receipt.scope_ref},
        occurrence: {"edit", receipt.occurrence_ref},
        reasons: [{"mention", receipt.instance_id, 1}]
      }

      {proof, sample} =
        SqlCapture.capture("edit", "inbox-proof", fn -> proofs(ctx.registry, recipient, row) end)

      assert {:ok, {visible, _, %{1 => %{thread: unquote(thread)}}}} = proof

      IO.inspect(
        {unquote(thread), SqlCapture.counts(sample.queries)["select-count"], sample.elapsedUs},
        label: "article edit inbox proof"
      )

      assert visible == MapSet.new([1])

      assert {:error, :unavailable} =
               proofs(ctx.registry, recipient, %{
                 row
                 | occurrence: {"publication", receipt.occurrence_ref}
               })

      assert {:ok, _} =
               publish(article, community, editor, mock_body_bag(mock_rich_text("移除提及")))

      assert {:ok, {none, _, %{}}} = proofs(ctx.registry, recipient, row)
      assert MapSet.size(none) == 0

      assert {:error, _} = Messaging.inbox_detail(recipient.id, display)

      retraction =
        Repo.get_by!(Event, type: "article_edit_mention_retracted", causation_id: first.id)

      assert :completed = consume(ctx.registry, retraction)
      assert {:ok, %{mention: 0}} = Messaging.NotificationRead.summary(recipient.id)

      assert {:ok, _} = publish(article, community, editor, body)

      second =
        Repo.one!(
          from(e in Event,
            where:
              e.type == "article_edit_mention_recorded" and e.id != ^first.id and
                fragment("?->>'article_ref' = ?", e.payload, ^article.id)
          )
        )

      refute second.operation_ref == first.operation_ref
      refute second.suboperation_ref == first.suboperation_ref
      assert :completed = consume(ctx.registry, second)
      assert {:ok, %{mention: 1}} = Messaging.NotificationRead.summary(recipient.id)

      if unquote(thread) == :post do
        operation = Ecto.UUID.generate()
        assert %{"affectedCount" => 1} = gq_mutation(conn, @all, %{operation: operation})
        assert %{"affectedCount" => 1} = gq_mutation(conn, @all, %{operation: operation})
        assert %{"entries" => [%{"read" => true}]} = gq_query(conn, @mentions, cursor)

        {:ok, other} = mock_community(editor)

        assert {:ok, _} =
                 CMS.Articles.mirror(
                   other,
                   article.id,
                   [],
                   editor,
                   community,
                   Ecto.UUID.generate()
                 )

        assert {:ok, _} =
                 CMS.Articles.unmirror(community, article.id, editor, Ecto.UUID.generate())

        closed =
          Repo.get_by!(Event, type: "article_edit_mention_retracted", causation_id: second.id)

        assert :completed = consume(ctx.registry, closed)
        assert {:ok, %{mention: 0}} = Messaging.NotificationRead.summary(recipient.id)
      end
    end
  end

  test "审核期间仅登记待公开依据，解除时冻结本人渠道", ctx do
    {community, view, _, editor} = mock_article(:post)
    article = Repo.get!(Article, view.id)
    {:ok, recipient} = db_insert(:user)
    {:ok, reviewer} = db_insert(:user)

    %CMS.Model.CommunityAdmin{}
    |> CMS.Model.CommunityAdmin.changeset(%{
      user_id: reviewer.id,
      community_id: community.id,
      permissions: %{"review.decide" => true}
    })
    |> Repo.insert!()

    decide = fn action ->
      CMS.decide_review_target(
        "article:#{article.id}",
        "community:#{community.id}",
        action,
        reviewer,
        Ecto.UUID.generate()
      )
    end

    assert {:ok, _} = decide.(:reject)
    body = mention_body(recipient)
    assert {:ok, _} = publish(article, community, editor, body)

    waiting =
      Repo.one!(
        from(e in Event,
          where:
            e.type == "article_edit_mention_waiting" and
              fragment("?->>'article_ref' = ?", e.payload, ^article.id)
        )
      )

    refute Repo.get_by(Receipt, instance_id: waiting.suboperation_ref)

    assert {:ok, _} =
             Messaging.update_direct_preferences(recipient, Ecto.UUID.generate(), %{
               enabled: true,
               generation: 0
             })

    assert {:ok, _} =
             Repo.transact_result(fn ->
               assert {:ok, requests} =
                        CMS.Review.Requests.current_for_scope_in_transaction(%{
                          type: :article,
                          article_id: article.id,
                          community_id: community.id
                        })

               for request <- requests, request.state == :queued do
                 assert {:ok, _} = CMS.Review.Requests.claim_in_transaction(request.id)

                 assert {:ok, _} =
                          CMS.Review.Requests.complete_in_transaction(request.id, %{
                            "status" => "clear"
                          })
               end

               {:ok, :reviewed}
             end)

    assert {:ok, _} = decide.(:approve)
    ready = origin(article)
    assert ready.suboperation_ref == waiting.suboperation_ref
    assert ready.operation_ref == waiting.operation_ref
    assert ready.payload["generation"] == 1
    assert :completed = consume(ctx.registry, ready)
    assert {:ok, %{mention: 1}} = Messaging.NotificationRead.summary(recipient.id)
  end

  defp mention_body(recipient) do
    mock_body_bag(
      Jason.encode!([
        %{
          "type" => "p",
          "children" => [
            %{
              "type" => "mention",
              "key" => "user:#{recipient.login}",
              "children" => [%{"text" => recipient.login}]
            }
          ]
        }
      ])
    )
  end

  defp origin(article) do
    Repo.one!(
      from(e in Event,
        where:
          e.type == "article_edit_mention_recorded" and
            fragment("?->>'article_ref' = ?", e.payload, ^article.id)
      )
    )
  end

  defp publish(article, community, editor, body) do
    draft = Repo.get_by!(ArticleWorkingCopy, article_id: article.id, scope_type: :default)
    public = Repo.get!(ArticlePublic, article.id)

    assert {:ok, saved} =
             CMS.Articles.save_working_copy(
               article,
               community,
               draft.id,
               %{body_bag: body},
               draft.revision,
               editor,
               Ecto.UUID.generate()
             )

    CMS.Articles.publish_article(
      article,
      community,
      %{working_copy_id: draft.id, revision: saved.revision},
      public.snapshot_id,
      editor,
      Ecto.UUID.generate()
    )
  end

  defp consume(registry, event) do
    assert {:ok, _} = EventHub.handoff(registry, event.id, %{})
    item = Repo.get_by!(WorkItem, event_id: event.id)
    assert {:ok, claim} = EventHub.WorkItems.claim(item.id)
    assert {:ok, [result]} = EventHub.Runner.run(registry, :article_edit_mention, [claim])
    result.status
  end

  defp proofs(registry, recipient, row) do
    Repo.transact_result(fn -> EditMention.proofs(recipient.id, [row], registry) end)
  end
end
