defmodule GroupherServer.Test.CMS.MentionsDocCommentJointTest do
  @moduledoc "Doc Comment Mentions use one stable Doc parent and current edges."
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{CMS, EventHub, Jobs, Messaging, Performance, Repo}
  alias CMS.Model.Mentions.Relation

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticleHistoryOwner,
    ArticlePublic,
    ArticleWorkingCopy,
    CommentBody,
    ArticleLifecycle
  }

  alias CMS.Outbox.Event
  alias Messaging.Model.Mention
  alias Jobs.CMSMentionNotifier
  alias Performance.SqlCapture

  setup tags do
    if tags[:live_direct_mentions] do
      key = :event_hub_live_scopes
      previous = Application.get_env(:groupher_server, key, [])
      Application.put_env(:groupher_server, key, Enum.uniq([:direct_mentions | previous]))
      EventHub.install_registry!()

      on_exit(fn ->
        Application.put_env(:groupher_server, key, previous)
        EventHub.install_registry!()
      end)
    end

    {community, doc, _, author} = mock_article(:doc)
    {_, target, _, _} = mock_article(:blog, community, author)
    {:ok, recipient} = db_insert(:user)

    if tags[:live_direct_mentions] do
      assert {:ok, _} =
               Messaging.update_direct_preferences(recipient, Ecto.UUID.generate(), %{
                 enabled: true,
                 generation: 0
               })
    end

    {:ok,
     %{
       community: community,
       doc: doc,
       author: author,
       target: target,
       recipient: recipient
     }}
  end

  test "editing a Post comment before projection preserves the original Inbox occurrence", ctx do
    assert {:error, :event_hub_disabled} = EventHub.live_registry(:direct_mentions)

    assert {:ok, _} =
             Messaging.update_direct_preferences(ctx.recipient, Ecto.UUID.generate(), %{
               enabled: true,
               generation: 0
             })

    {_, post, _, _} = mock_article(:post, ctx.community, ctx.author)

    assert {:ok, comment} =
             CMS.Comments.create_comment(:post, post, bag(ctx), ctx.author, Ecto.UUID.generate())

    parent = Repo.get_by!(Event, event: "comment.post_created", resource_id: post.id)
    assert is_nil(parent.data["mention_notification"])
    edge = Repo.get_by!(Relation, source_comment_id: comment.id, target_user_id: ctx.recipient.id)
    body = Repo.get_by!(CommentBody, comment_id: comment.id)

    origin =
      Repo.get_by!(EventHub.Model.Event,
        type: "post_comment_noticed",
        suboperation_ref: "#{edge.source_binding_ref}:#{ctx.recipient.id}"
      )

    assert {:ok, _} =
             CMS.Comments.update_comment(
               comment,
               bag(ctx, "Edited "),
               body.version,
               ctx.author,
               Ecto.UUID.generate()
             )

    assert Repo.get!(Relation, edge.id).comment_version == body.version + 1
    assert {:ok, :applied} = CMS.Comments.PostCreated.project(parent)
    job = Repo.get_by!(Event, event: "comment.inbox_delivery", resource_id: origin.id)
    assert {:ok, :pass} = deliver_event(job.id)
    assert {:ok, :pass} = deliver_event(job.id)

    assert {:ok, %{entries: [%{read_ref: _}]}} =
             Messaging.inbox_page(ctx.recipient.id, :mention, 10, nil)

    assert Repo.aggregate(from(m in Mention, where: m.to_user_id == ^ctx.recipient.id), :count) ==
             0
  end

  test "multiple discussion Comments share the stable Doc parent and notify once", ctx do
    enable_direct(ctx.recipient)

    comments =
      for _ <- 1..2 do
        comment = doc_comment(ctx)
        origin = original_doc_notice(comment)
        assert origin.payload["article_ref"] == ctx.doc.id
        assert origin.payload["occurrence_ref"] == Integer.to_string(comment.id)
        assert {:ok, :pass} = deliver_event(doc_job(origin).id)
        assert {:ok, :pass} = deliver_event(doc_job(origin).id)
        comment
      end

    assert Enum.all?(comments, fn comment ->
             Repo.aggregate(
               from(r in Relation,
                 where: r.source_comment_id == ^comment.id and r.source_parent_id == ^ctx.doc.id
               ),
               :count
             ) == 2
           end)

    {read, sample} =
      SqlCapture.capture("doc", "comment-mentions", fn ->
        Messaging.inbox_page(ctx.recipient.id, :mention, 10, nil)
      end)

    assert {:ok, %{entries: [first, second]}} = read

    IO.inspect({SqlCapture.counts(sample.queries)["select-count"], sample.elapsedUs},
      label: "Doc two-comment Inbox"
    )

    refute first.id == second.id
    assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.author.id, :mention, 10, nil)
    assert legacy_count(ctx) == 0
  end

  test "Doc Comment mention capture uses the request Community with multiple history owners",
       ctx do
    {:ok, request_community} = mock_community(ctx.author)
    GroupherServer.Test.DocsPublicReadFixture.publish_peer(ctx.doc, request_community)

    binding =
      Repo.get_by!(ArticleBinding, article_id: ctx.doc.id, community_id: request_community.id)

    assert Repo.aggregate(
             from(owner in ArticleHistoryOwner, where: owner.article_id == ^ctx.doc.id),
             :count
           ) == 2

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               request_community,
               :doc,
               binding.inner_id,
               bag(ctx),
               ctx.author,
               Ecto.UUID.generate()
             )

    origin = original_doc_notice(comment)
    assert origin.payload["community_ref"] == request_community.ref
    assert origin.payload["physical_binding_id"] == binding.id

    assert Repo.get!(CMS.Model.BindingInstance, origin.payload["scope_ref"]).community_id ==
             request_community.id
  end

  @tag :live_direct_mentions
  test "Article Snapshot publication delivers its User mention once", ctx do
    {_, post, _, _} = mock_article(:post, ctx.community, ctx.author)
    article = Repo.get!(Article, post.id)
    work = Repo.get_by!(ArticleWorkingCopy, article_id: article.id)
    previous = Repo.get!(ArticlePublic, article.id)

    assert {:ok, saved} =
             CMS.Articles.save_working_copy(
               article,
               ctx.community,
               work.id,
               %{body_bag: bag(ctx)},
               work.revision,
               ctx.author,
               Ecto.UUID.generate()
             )

    assert {:ok, %{public: public}} =
             CMS.Articles.publish_article(
               article,
               ctx.community,
               %{working_copy_id: work.id, revision: saved.revision},
               previous.snapshot_id,
               ctx.author,
               Ecto.UUID.generate()
             )

    refute Repo.get_by(Event, event: "mention.notify", resource_id: "post:#{article.id}")

    origin =
      Repo.one!(
        from(e in EventHub.Model.Event,
          where:
            e.type == "article_edit_mention_recorded" and
              fragment("?->>'article_ref' = ?", e.payload, ^article.id)
        )
      )

    assert origin.payload["selection_ref"] == public.snapshot_id
    assert origin.payload["generation"] == 1
    assert {:ok, registry} = EventHub.live_registry(:direct_mentions)
    assert {:ok, _} = EventHub.handoff(registry, origin.id, %{})

    assert {:ok, [%{status: :completed}]} =
             EventHub.consume(registry, :article_edit_mention, 0, 1)

    assert {:ok, _} = EventHub.handoff(registry, origin.id, %{})
    assert {:ok, []} = EventHub.consume(registry, :article_edit_mention, 0, 1)

    assert {:ok, %{entries: [%{read_ref: _}]}} =
             Messaging.inbox_page(ctx.recipient.id, :mention, 10, nil)

    assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.author.id, :mention, 10, nil)
    refute Repo.get_by(Mention, article_id: article.id, to_user_id: ctx.recipient.id)
  end

  test "unproved candidate IDs do not add recipients or consume legacy evidence", ctx do
    enable_direct(ctx.recipient)
    comment = doc_comment(ctx)
    origin = original_doc_notice(comment)
    {:ok, filtered} = db_insert(:user)
    candidates = Enum.sort([origin.payload["relation_ref"], Ecto.UUID.generate()])

    assert {:ok, old} =
             Repo.transact_result(fn ->
               CMS.Mentions.Effects.enqueue(
                 %{
                   "source_type" => "comment",
                   "source_ref" => comment.id,
                   "binding_id" => origin.payload["physical_binding_id"],
                   "community_id" => ctx.community.id,
                   "binding_ref" => origin.payload["scope_ref"],
                   "selection_ref" => origin.payload["selection_ref"],
                   "body_hash" => origin.payload["body_hash"],
                   "instance_ids" => candidates
                 },
                 Ecto.UUID.generate()
               )
             end)

    assert {:cancel, :mention_origin_unverified} = deliver_event(old.id)
    assert Repo.get!(Event, old.id) == old
    assert {:ok, :pass} = deliver_event(doc_job(origin).id)
    assert {:ok, %{entries: [_]}} = Messaging.inbox_page(ctx.recipient.id, :mention, 10, nil)
    assert {:ok, %{entries: []}} = Messaging.inbox_page(filtered.id, :mention, 10, nil)
    assert legacy_count(ctx) == 0
  end

  test "永久墓碑终止 Doc 评论引用，旧通知不能发送", ctx do
    enable_direct(ctx.recipient)
    comment = doc_comment(ctx)
    origin = original_doc_notice(comment)

    assert Repo.aggregate(from(e in Relation, where: e.source_comment_id == ^comment.id), :count) ==
             2

    comment = Map.put(comment, :request_community_slug, ctx.community.slug)
    assert {:ok, _} = CMS.Comments.delete_comment(comment, ctx.author, Ecto.UUID.generate())

    refute Repo.exists?(
             from(r in Relation,
               where: r.source_comment_id == ^comment.id or r.target_comment_id == ^comment.id
             )
           )

    assert {:error, :mention_focus_unavailable} =
             CMS.Mentions.mentions(ctx.community.slug, {:comment, comment.id})

    assert {:ok, %{entries: []}} =
             CMS.Mentions.mentioned_by(ctx.community.slug, {:user, ctx.recipient.id})

    recheck =
      Repo.get_by!(EventHub.Model.Event,
        type: "post_comment_notice_rechecked",
        causation_id: origin.id
      )

    assert {:ok, :pass} = deliver_event(doc_job(recheck).id)
    assert {:ok, :pass} = deliver_event(doc_job(origin).id)
    assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.recipient.id, :mention, 10, nil)
    assert legacy_count(ctx) == 0
  end

  test "pending Doc Comment waits for its parent to become readable again", ctx do
    enable_direct(ctx.recipient)
    deadline = DateTime.to_unix(DateTime.utc_now()) + 604_800
    test_settings(doc_mention_test_deadline: deadline)
    comment = doc_comment(ctx)
    origin = original_doc_notice(comment)
    job = doc_job(origin)
    doc_state(ctx, :draft)

    assert {:error, :mention_focus_unavailable} =
             CMS.Mentions.mentions(ctx.community.slug, {:article, ctx.doc.id})

    assert {:snooze, 3600} = deliver_event(job.id)
    assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.recipient.id, :mention, 10, nil)

    waiting =
      Repo.get_by!(EventHub.Model.Event,
        type: "doc_comment_notice_deferred",
        causation_id: origin.id
      )

    assert waiting.payload["expires_at"] == deadline
    doc_state(ctx, :published)
    due(job)
    assert {:ok, :pass} = deliver_event(job.id)
    assert {:ok, :pass} = deliver_event(job.id)

    assert {:ok, %{entries: [%{id: id, read_ref: ref}]}} =
             Messaging.inbox_page(ctx.recipient.id, :mention, 10, nil)

    assert {:ok, %{affected_count: 1}} = Messaging.confirm_inbox(ctx.recipient.id, ref)
    doc_state(ctx, :draft)
    hidden = restore_check(ctx)
    assert {:ok, :pass} = deliver_event(doc_job(hidden).id)
    assert {:ok, :pass} = deliver_event(doc_job(recheck_for(hidden, origin)).id)
    assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.recipient.id, :mention, 10, nil)

    test_settings(doc_mention_test_clock: deadline)
    doc_state(ctx, :published)
    restored = restore_check(ctx)
    assert {:ok, :pass} = deliver_event(doc_job(restored).id)
    assert {:ok, :pass} = deliver_event(doc_job(recheck_for(restored, origin)).id)

    assert {:ok, %{entries: [%{id: ^id, read: true}]}} =
             Messaging.inbox_page(ctx.recipient.id, :mention, 10, nil)
  end

  test "restricted Doc Comment expires at the original waiting deadline", ctx do
    enable_direct(ctx.recipient)
    deadline = DateTime.to_unix(DateTime.utc_now()) + 604_800
    test_settings(doc_mention_test_deadline: deadline)
    comment = doc_comment(ctx)
    origin = original_doc_notice(comment)
    job = doc_job(origin)
    doc_state(ctx, :draft)
    assert {:snooze, 3600} = deliver_event(job.id)

    test_settings(doc_mention_test_clock: deadline)
    due(job)
    assert {:ok, :pass} = deliver_event(job.id)
    doc_state(ctx, :published)

    page = restore_check(ctx)

    assert {:ok, :pass} = deliver_event(doc_job(page).id)

    recheck =
      Repo.get_by!(EventHub.Model.Event,
        type: "post_comment_notice_rechecked",
        causation_id: origin.id
      )

    assert {:ok, :pass} = deliver_event(doc_job(recheck).id)
    assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.recipient.id, :mention, 10, nil)
    assert legacy_count(ctx) == 0
  end

  test "a newer Doc Comment revision keeps the pending original occurrence once", ctx do
    enable_direct(ctx.recipient)
    comment = doc_comment(ctx)
    origin = original_doc_notice(comment)
    edge = Repo.get!(Relation, origin.payload["relation_ref"])
    body = Repo.get_by!(CommentBody, comment_id: comment.id)
    comment = Map.put(comment, :request_community_slug, ctx.community.slug)

    assert {:ok, _} =
             CMS.Comments.update_comment(
               comment,
               bag(ctx, "Edited "),
               body.version,
               ctx.author,
               Ecto.UUID.generate()
             )

    assert original_doc_notice(comment).id == origin.id
    assert Repo.get!(Relation, edge.id).comment_version == body.version + 1
    assert {:ok, :pass} = deliver_event(doc_job(origin).id)
    assert {:ok, :pass} = deliver_event(doc_job(origin).id)
    assert {:ok, %{entries: [_]}} = Messaging.inbox_page(ctx.recipient.id, :mention, 10, nil)
    assert legacy_count(ctx) == 0
  end

  test "a missing Doc recovery deadline cannot release a first delivery", ctx do
    enable_direct(ctx.recipient)
    origin = ctx |> doc_comment() |> original_doc_notice()
    job = doc_job(origin)
    doc_state(ctx, :draft)
    assert {:snooze, 3600} = deliver_event(job.id)

    waiting =
      Repo.get_by!(EventHub.Model.Event,
        type: "doc_comment_notice_deferred",
        causation_id: origin.id
      )

    refute Map.has_key?(waiting.payload, "expires_at")
    doc_state(ctx, :published)
    page = restore_check(ctx)
    assert {:ok, :pass} = deliver_event(doc_job(page).id)

    recheck =
      Repo.get_by!(EventHub.Model.Event,
        type: "post_comment_notice_rechecked",
        causation_id: origin.id,
        operation_ref: page.operation_ref
      )

    assert {:snooze, 3600} = deliver_event(doc_job(recheck).id)
    assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.recipient.id, :mention, 10, nil)
  end

  defp recheck_for(page, origin) do
    Repo.get_by!(EventHub.Model.Event,
      type: "post_comment_notice_rechecked",
      causation_id: origin.id,
      operation_ref: page.operation_ref
    )
  end

  defp restore_check(ctx) do
    operation = Ecto.UUID.generate()

    assert {:ok, _} =
             Repo.transact_result(fn ->
               CMS.Comments.NoticeFact.recheck_docs_in_transaction(
                 [ctx.doc.id],
                 ctx.community.id,
                 operation
               )
             end)

    Repo.get_by!(EventHub.Model.Event, type: "post_comment_review_page", operation_ref: operation)
  end

  defp enable_direct(recipient) do
    assert {:ok, _} =
             Messaging.update_direct_preferences(recipient, Ecto.UUID.generate(), %{
               enabled: true,
               generation: 0
             })
  end

  defp doc_comment(ctx) do
    assert {:ok, comment} =
             CMS.Comments.create_comment(
               ctx.community,
               :doc,
               ctx.doc.inner_id,
               bag(ctx),
               ctx.author,
               Ecto.UUID.generate()
             )

    comment
  end

  defp original_doc_notice(comment) do
    Repo.one!(
      from(e in EventHub.Model.Event,
        where:
          e.type == "post_comment_noticed" and
            fragment("?->>'comment_id' = ?", e.payload, ^Integer.to_string(comment.id))
      )
    )
  end

  defp doc_job(origin) do
    Repo.get_by!(Event, event: "comment.inbox_delivery", resource_id: origin.id)
  end

  defp legacy_count(ctx) do
    Repo.aggregate(from(m in Mention, where: m.to_user_id == ^ctx.recipient.id), :count)
  end

  defp due(job) do
    Repo.update_all(from(e in Event, where: e.id == ^job.id),
      set: [available_at: DateTime.utc_now(:second)]
    )
  end

  defp doc_state(ctx, state) do
    Repo.update_all(from(l in ArticleLifecycle, where: l.article_id == ^ctx.doc.id),
      set: [state: state]
    )
  end

  defp test_settings(settings) do
    for {key, value} <- settings do
      previous = Application.fetch_env(:groupher_server, key)
      Application.put_env(:groupher_server, key, value)

      on_exit(fn ->
        case previous do
          {:ok, original} -> Application.put_env(:groupher_server, key, original)
          :error -> Application.delete_env(:groupher_server, key)
        end
      end)
    end
  end

  defp bag(ctx, prefix \\ "Hello ") do
    ast = [
      %{
        "type" => "p",
        "id" => "joint",
        "children" => [
          %{"text" => prefix},
          %{
            "type" => "mention",
            "key" => "blog:#{ctx.target.id}",
            "value" => "Target",
            "children" => [%{"text" => ""}]
          },
          %{
            "type" => "mention",
            "key" => "user:#{ctx.recipient.login}",
            "value" => "Recipient",
            "children" => [%{"text" => ""}]
          }
        ]
      }
    ]

    mock_body_bag(Jason.encode!(ast))
  end

  defp deliver_event(event_id) do
    CMSMentionNotifier.perform(%Oban.Job{
      args: %{"event_id" => event_id},
      attempt: 1,
      max_attempts: 5
    })
  end
end
