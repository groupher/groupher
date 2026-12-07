defmodule GroupherServer.Test.CMS.MentionsDocCommentJointTest do
  @moduledoc "Doc Comment Mentions use one stable Doc parent and current edges."
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{CMS, Jobs, Messaging, Repo}
  alias CMS.Model.Mentions.{Edge, Endpoint}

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

  setup do
    {community, doc, _, author} = mock_article(:doc)
    {_, target, _, _} = mock_article(:blog, community, author)
    {:ok, recipient} = db_insert(:user)

    {:ok,
     %{
       community: community,
       doc: doc,
       author: author,
       target: target,
       recipient: recipient
     }}
  end

  test "editing a Post comment carries an unscheduled mention into its new revision", ctx do
    {_, post, _, _} = mock_article(:post, ctx.community, ctx.author)
    command = Ecto.UUID.generate()

    assert {:ok, comment} =
             CMS.Comments.create_comment(:post, post, bag(ctx), ctx.author, command)

    parent = Repo.get_by!(Event, event: "comment.post_created", resource_id: post.id)
    endpoint = Repo.get_by!(Endpoint, type: :comment, comment_id: comment.id)

    assert %{
             "source_endpoint_id" => endpoint_id,
             "notify_user_ids" => [recipient_id]
           } = parent.data["mention_notification"]

    assert endpoint_id == endpoint.id
    assert recipient_id == ctx.recipient.id
    refute Repo.get_by(Event, event: "mention.notify", resource_id: endpoint.id)

    body = Repo.get_by!(CommentBody, comment_id: comment.id)

    assert {:ok, _} =
             CMS.Comments.update_comment(
               comment,
               bag(ctx, "Edited "),
               body.version,
               ctx.author,
               Ecto.UUID.generate()
             )

    notification = Repo.get_by!(Event, event: "mention.notify", resource_id: endpoint.id)
    assert notification.data["notify_user_ids"] == [ctx.recipient.id]
    assert {:ok, :pass} = project(endpoint.id)
    assert {:ok, :pass} = project(endpoint.id)

    assert Repo.aggregate(from(m in Mention, where: m.to_user_id == ^ctx.recipient.id), :count) ==
             1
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

        endpoint = Repo.get_by!(Endpoint, type: :comment, comment_id: comment.id)
        assert {:ok, :pass} = project(endpoint.id)
        assert {:ok, :pass} = project(endpoint.id)
        {comment, endpoint}
      end

    parent = Repo.get_by!(Endpoint, type: :doc, article_id: ctx.doc.id)

    assert Enum.all?(comments, fn {_comment, endpoint} ->
             endpoint.parent_endpoint_id == parent.id
           end)

    assert Repo.aggregate(
             from(e in Endpoint, where: e.type == :doc and e.article_id == ^ctx.doc.id),
             :count
           ) == 1

    assert Repo.aggregate(from(m in Mention, where: m.to_user_id == ^ctx.recipient.id), :count) ==
             2

    {comment, endpoint} = hd(comments)

    original_edges =
      Repo.all(from(edge in Edge, where: edge.source_endpoint_id == ^endpoint.id))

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

    assert {:ok, :pass} = project(endpoint.id)

    assert Repo.aggregate(from(m in Mention, where: m.to_user_id == ^ctx.recipient.id), :count) ==
             2

    assert Repo.all(from(edge in Edge, where: edge.source_endpoint_id == ^endpoint.id))
           |> Enum.map(&{&1.edge_key, &1.mentioned_at})
           |> Enum.sort() ==
             original_edges |> Enum.map(&{&1.edge_key, &1.mentioned_at}) |> Enum.sort()
  end

  test "Doc Comment mention capture uses the request Community with multiple history owners",
       ctx do
    {request_community, _, _, _} = mock_article(:post)

    assert {:ok, _binding} =
             Repo.insert(
               ArticleBinding.changeset(%ArticleBinding{}, %{
                 article_id: ctx.doc.id,
                 community_id: request_community.id
               }),
               mode: :savepoint
             )

    assert Repo.aggregate(
             from(owner in ArticleHistoryOwner, where: owner.article_id == ^ctx.doc.id),
             :count
           ) == 2

    assert {:ok, %{comment: comment}} =
             CMS.Comments.Commands.Create.create(
               :doc,
               %{id: ctx.doc.id, community: ctx.community},
               bag(ctx),
               ctx.author,
               Ecto.UUID.generate()
             )

    operation_ref = Ecto.UUID.generate()

    assert {:ok, {:ok, _captured}} =
             Repo.transaction(fn ->
               CMS.Comments.Mentions.update(comment, operation_ref, request_community.id)
             end)

    endpoint = Repo.get_by!(Endpoint, type: :comment, comment_id: comment.id)

    assert %Event{data: %{"community_id" => community_id}} =
             Repo.get_by!(Event,
               event: "mention.notify",
               resource_id: endpoint.id,
               operation_ref: operation_ref
             )

    assert community_id == request_community.id
  end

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

    endpoint = Repo.get_by!(Endpoint, type: :post, article_id: article.id)
    assert {:ok, :pass} = project(endpoint.id)
    assert {:ok, :pass} = project(endpoint.id)
    mention = Repo.get_by!(Mention, article_id: article.id, to_user_id: ctx.recipient.id)
    assert mention.content_token == "article-snapshot:#{public.snapshot_id}"
    assert Repo.aggregate(from(m in Mention, where: m.article_id == ^article.id), :count) == 1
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

    endpoint = Repo.get_by!(Endpoint, type: :comment, comment_id: comment.id)
    event = Repo.get_by!(Event, event: "mention.notify", resource_id: endpoint.id)
    {:ok, filtered} = db_insert(:user)
    candidates = [ctx.recipient.id, ctx.author.id, filtered.id]

    event
    |> Event.changeset(%{data: Map.put(event.data, "notify_user_ids", candidates)})
    |> Repo.update!()

    assert {:ok, :pass} = deliver_event(event.id)
    assert Repo.get!(Event, event.id).data["consumed_user_ids"] == candidates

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

  test "soft deleting a Doc Comment keeps its incoming and outgoing edges", ctx do
    {:ok, comment} =
      CMS.Comments.create_comment(
        ctx.community,
        :doc,
        ctx.doc.inner_id,
        bag(ctx),
        ctx.author,
        Ecto.UUID.generate()
      )

    endpoint = Repo.get_by!(Endpoint, type: :comment, comment_id: comment.id)

    before_edges =
      Repo.all(from(edge in Edge, where: edge.source_endpoint_id == ^endpoint.id))

    assert length(before_edges) == 2

    comment = Map.put(comment, :request_community_slug, ctx.community.slug)
    assert {:ok, _} = CMS.Comments.delete_comment(comment, ctx.author, Ecto.UUID.generate())

    assert Repo.all(from(edge in Edge, where: edge.source_endpoint_id == ^endpoint.id))
           |> Enum.map(& &1.edge_key)
           |> Enum.sort() == Enum.map(before_edges, & &1.edge_key) |> Enum.sort()

    focus = %{type: :doc, article_inner_id: ctx.doc.inner_id}

    assert {:ok, seeds} =
             CMS.page_mention_graph_article_comments(ctx.community.slug, focus, nil, 20)

    assert Enum.any?(seeds.comments, &(&1.comment_inner_id == comment.inner_id))

    comment_focus = %{
      type: :comment,
      article_inner_id: ctx.doc.inner_id,
      comment_inner_id: comment.inner_id
    }

    assert {:ok, page} =
             CMS.page_mention_graph(
               ctx.community.slug,
               comment_focus,
               nil,
               20
             )

    assert Enum.any?(page.nodes, &(&1.type == :comment and &1.status == :deleted))
    assert length(page.edges) == 1
    assert Enum.any?(page.nodes, &(&1.type == :blog))

    assert {:ok, :pass} = project(endpoint.id)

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

    endpoint = Repo.get_by!(Endpoint, type: :comment, comment_id: comment.id)
    event = Repo.get_by!(Event, event: "mention.notify", resource_id: endpoint.id)

    Repo.update_all(
      from(state in ArticleLifecycle,
        where: state.article_id == ^ctx.doc.id
      ),
      set: [state: :deleted]
    )

    refute CMS.ArtimentMentions.Query.source_visible?(endpoint, ctx.community.id)

    doc_focus = %{type: :doc, article_inner_id: ctx.doc.inner_id}

    assert {:ok, graph} =
             CMS.page_mention_graph(ctx.community.slug, doc_focus, nil, 20)

    assert Enum.any?(graph.nodes, &(&1.type == :doc and &1.status == :deleted))

    assert {:snooze, 3_600} = project(endpoint.id)
    assert Repo.get!(Event, event.id).status != :done

    assert Repo.aggregate(from(m in Mention, where: m.to_user_id == ^ctx.recipient.id), :count) ==
             0

    Repo.update_all(
      from(state in ArticleLifecycle,
        where: state.article_id == ^ctx.doc.id
      ),
      set: [state: :published]
    )

    assert {:ok, :pass} = project(endpoint.id)
    assert Repo.get!(Event, event.id).status == :done

    assert Repo.aggregate(from(m in Mention, where: m.to_user_id == ^ctx.recipient.id), :count) ==
             1

    assert {:ok, :pass} = project(endpoint.id)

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

    endpoint = Repo.get_by!(Endpoint, type: :comment, comment_id: comment.id)
    event = Repo.get_by!(Event, event: "mention.notify", resource_id: endpoint.id)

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

    assert {:ok, :pass} = project(endpoint.id)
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

    endpoint = Repo.get_by!(Endpoint, type: :comment, comment_id: comment.id)
    first_event = Repo.get_by!(Event, event: "mention.notify", resource_id: endpoint.id)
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

    events = Repo.all(from(event in Event, where: event.resource_id == ^endpoint.id))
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

  defp project(endpoint_id) do
    case Repo.one(
           from(event in Event,
             where: event.event == "mention.notify" and event.resource_id == ^endpoint_id,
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
