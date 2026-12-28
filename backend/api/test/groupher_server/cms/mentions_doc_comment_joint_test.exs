defmodule GroupherServer.Test.CMS.MentionsDocCommentJointTest do
  @moduledoc "Doc Comment Mentions use one stable Doc parent and current edges."
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{CMS, EventHub, Jobs, Messaging, Repo}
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
    comments =
      for _ <- 1..2 do
        {:ok, %{comment: comment}} =
          CMS.Comments.Commands.Create.create(
            :doc,
            %{id: ctx.doc.id, community: ctx.community},
            bag(ctx),
            ctx.author,
            Ecto.UUID.generate()
          )

        resource = "comment:#{comment.id}"
        assert {:ok, :pass} = project(resource)
        assert {:ok, :pass} = project(resource)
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

    assert Repo.aggregate(from(m in Mention, where: m.to_user_id == ^ctx.recipient.id), :count) ==
             2

    comment = hd(comments)
    resource = "comment:#{comment.id}"

    original_edges =
      Repo.all(from(edge in Relation, where: edge.source_comment_id == ^comment.id))

    assert length(original_edges) == 2
    body = Repo.get_by!(CommentBody, comment_id: comment.id)
    comment = Map.put(comment, :request_community_slug, ctx.community.slug)

    assert {:ok, _} =
             CMS.Comments.update_comment(
               comment,
               bag(ctx),
               body.version,
               ctx.author,
               Ecto.UUID.generate()
             )

    assert {:ok, :pass} = project(resource)

    assert Repo.aggregate(from(m in Mention, where: m.to_user_id == ^ctx.recipient.id), :count) ==
             2

    assert Repo.all(from(edge in Relation, where: edge.source_comment_id == ^comment.id))
           |> Enum.map(&{&1.id, &1.first_seen_at})
           |> Enum.sort() ==
             original_edges |> Enum.map(&{&1.id, &1.first_seen_at}) |> Enum.sort()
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

    event = Repo.get_by!(Event, event: "mention.notify", resource_id: "comment:#{comment.id}")
    assert event.data["community_id"] == request_community.id
    assert event.data["binding_id"] == binding.id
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

  test "the consumed marker records handled candidates rather than delivered users", ctx do
    {:ok, %{comment: comment}} =
      CMS.Comments.Commands.Create.create(
        :doc,
        %{id: ctx.doc.id, community: ctx.community},
        bag(ctx),
        ctx.author,
        Ecto.UUID.generate()
      )

    resource = "comment:#{comment.id}"
    event = Repo.get_by!(Event, event: "mention.notify", resource_id: resource)
    {:ok, filtered} = db_insert(:user)

    candidates =
      Enum.sort(event.data["instance_ids"] ++ [Ecto.UUID.generate(), Ecto.UUID.generate()])

    event
    |> Event.changeset(%{data: Map.put(event.data, "instance_ids", candidates)})
    |> Repo.update!()

    assert {:ok, :pass} = deliver_event(event.id)
    assert Repo.get!(Event, event.id).data["consumed_instance_ids"] == candidates

    assert Repo.exists?(
             from(m in Mention,
               where: m.to_user_id == ^ctx.recipient.id and m.comment_id == ^comment.id
             )
           )

    refute Repo.exists?(
             from(m in Mention,
               where:
                 m.to_user_id in ^[ctx.author.id, filtered.id] and m.comment_id == ^comment.id
             )
           )
  end

  test "永久墓碑终止 Doc 评论引用，旧通知不能发送", ctx do
    {:ok, comment} =
      CMS.Comments.create_comment(
        ctx.community,
        :doc,
        ctx.doc.inner_id,
        bag(ctx),
        ctx.author,
        Ecto.UUID.generate()
      )

    resource = "comment:#{comment.id}"

    before_edges =
      Repo.all(from(edge in Relation, where: edge.source_comment_id == ^comment.id))

    assert length(before_edges) == 2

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

    assert {:ok, :pass} = project(resource)

    assert Repo.aggregate(from(m in Mention, where: m.to_user_id == ^ctx.recipient.id), :count) ==
             0
  end

  test "pending Comment notification waits for its parent to become readable again", ctx do
    {:ok, comment} =
      CMS.Comments.create_comment(
        ctx.community,
        :doc,
        ctx.doc.inner_id,
        bag(ctx),
        ctx.author,
        Ecto.UUID.generate()
      )

    resource = "comment:#{comment.id}"
    event = Repo.get_by!(Event, event: "mention.notify", resource_id: resource)

    Repo.update_all(
      from(state in ArticleLifecycle,
        where: state.article_id == ^ctx.doc.id
      ),
      set: [state: :deleted]
    )

    assert {:error, :mention_focus_unavailable} =
             CMS.Mentions.mentions(ctx.community.slug, {:article, ctx.doc.id})

    assert {:snooze, 3_600} = project(resource)
    assert Repo.get!(Event, event.id).status != :done

    assert Repo.aggregate(from(m in Mention, where: m.to_user_id == ^ctx.recipient.id), :count) ==
             0

    Repo.update_all(
      from(state in ArticleLifecycle,
        where: state.article_id == ^ctx.doc.id
      ),
      set: [state: :published]
    )

    assert {:ok, :pass} = project(resource)
    assert Repo.get!(Event, event.id).status == :done

    assert Repo.aggregate(from(m in Mention, where: m.to_user_id == ^ctx.recipient.id), :count) ==
             1

    assert {:ok, :pass} = project(resource)

    assert Repo.aggregate(from(m in Mention, where: m.to_user_id == ^ctx.recipient.id), :count) ==
             1
  end

  test "restricted Comment notification expires after seven days", ctx do
    {:ok, comment} =
      CMS.Comments.create_comment(
        ctx.community,
        :doc,
        ctx.doc.inner_id,
        bag(ctx),
        ctx.author,
        Ecto.UUID.generate()
      )

    resource = "comment:#{comment.id}"
    event = Repo.get_by!(Event, event: "mention.notify", resource_id: resource)

    Repo.update_all(
      from(state in ArticleLifecycle,
        where: state.article_id == ^ctx.doc.id
      ),
      set: [state: :deleted]
    )

    expired_at = DateTime.add(DateTime.utc_now(:second), -8 * 86_400, :second)

    Repo.update_all(from(row in Event, where: row.id == ^event.id),
      set: [inserted_at: expired_at]
    )

    assert {:ok, :pass} = project(resource)
    assert Repo.get!(Event, event.id).status == :done

    assert Repo.aggregate(from(m in Mention, where: m.to_user_id == ^ctx.recipient.id), :count) ==
             0
  end

  test "a newer Comment revision carries an undelivered User mention once", ctx do
    {:ok, comment} =
      CMS.Comments.create_comment(
        ctx.community,
        :doc,
        ctx.doc.inner_id,
        bag(ctx),
        ctx.author,
        Ecto.UUID.generate()
      )

    resource = "comment:#{comment.id}"
    first_event = Repo.get_by!(Event, event: "mention.notify", resource_id: resource)
    body = Repo.get_by!(CommentBody, comment_id: comment.id)
    comment = Map.put(comment, :request_community_slug, ctx.community.slug)

    assert {:ok, _} =
             CMS.Comments.update_comment(
               comment,
               bag(ctx),
               body.version,
               ctx.author,
               Ecto.UUID.generate()
             )

    events = Repo.all(from(event in Event, where: event.resource_id == ^resource))
    notifications = Enum.filter(events, &(&1.event == "mention.notify"))
    assert length(notifications) == 2
    [second_notification] = Enum.reject(notifications, &(&1.id == first_event.id))

    assert {:ok, :pass} =
             CMSMentionNotifier.perform(%Oban.Job{
               args: %{"event_id" => first_event.id},
               attempt: 1,
               max_attempts: 5
             })

    assert Repo.aggregate(from(m in Mention, where: m.to_user_id == ^ctx.recipient.id), :count) ==
             0

    assert {:ok, :pass} = deliver_event(second_notification.id)

    assert Repo.aggregate(from(m in Mention, where: m.to_user_id == ^ctx.recipient.id), :count) ==
             1

    assert {:ok, :pass} = deliver_event(second_notification.id)

    assert Repo.aggregate(from(m in Mention, where: m.to_user_id == ^ctx.recipient.id), :count) ==
             1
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

  defp project(resource) do
    case Repo.one(
           from(event in Event,
             where: event.event == "mention.notify" and event.resource_id == ^resource,
             order_by: [desc: event.inserted_at],
             limit: 1
           )
         ) do
      nil ->
        {:ok, :pass}

      event ->
        deliver_event(event.id)
    end
  end

  defp deliver_event(event_id) do
    CMSMentionNotifier.perform(%Oban.Job{
      args: %{"event_id" => event_id},
      attempt: 1,
      max_attempts: 5
    })
  end
end
