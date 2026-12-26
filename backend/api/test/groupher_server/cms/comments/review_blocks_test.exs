defmodule GroupherServer.Test.CMS.Comments.ReviewBlocksTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.{CMS, Passport, PublicCache, ReviewBot}

  alias CMS.Model.{CommentLifecycle, CommentReviewBlock, CommunityAdmin}
  alias Passport.Model.GlobalPassport
  alias CMS.Outbox.Event, as: OutboxEvent
  alias CMS.SearchArtiments.Capacity

  test "search capacity counts visible Comment bodies and retains the all-Comment total" do
    {community, article, _attrs, actor} = mock_article(:post)
    before = Capacity.measure().comments

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               community,
               :post,
               article_inner_id(article, community),
               mock_comment("Visible for capacity"),
               actor,
               Ecto.UUID.generate()
             )

    {docs_community, doc, _, doc_author} = mock_article(:doc)

    assert {:ok, doc_comment} =
             CMS.Comments.create_comment(
               docs_community,
               :doc,
               article_inner_id(doc, docs_community),
               mock_comment("Visible Doc comment"),
               doc_author,
               Ecto.UUID.generate()
             )

    {:ok, destination} = mock_community(doc_author)

    Repo.insert!(%CMS.Model.ArticleBinding{
      article_id: doc.id,
      community_id: destination.id,
      thread: :doc
    })

    visible = Capacity.measure().comments
    assert visible.searchable == before.searchable + 2
    assert visible.total == before.total + 2
    assert visible.maximum_body_bytes > 0

    for {comment_id, scope} <- [
          {comment.id, "platform"},
          {doc_comment.id, "community:#{docs_community.id}"}
        ] do
      assert {:ok, _} =
               Repo.transact_result(fn ->
                 lifecycle = Repo.get_by!(CommentLifecycle, comment_id: comment_id)
                 attrs = restriction_attrs(lifecycle, scope, "capacity")
                 CMS.Comments.Lifecycle.apply_review_block(lifecycle, attrs)
               end)
    end

    restricted = Capacity.measure().comments
    assert restricted.total == visible.total
    assert Map.delete(restricted, :total) == Map.delete(before, :total)
  end

  test "a plain Post Comment needs no mention endpoint or notification" do
    {community, article, _attrs, author} = mock_article(:post)

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               community,
               :post,
               article_inner_id(article, community),
               mock_comment("durable mention intent"),
               author,
               Ecto.UUID.generate()
             )

    refute Repo.get_by(CMS.Model.Mentions.Endpoint,
             type: :comment,
             comment_id: comment.id
           )

    event = Repo.get_by!(OutboxEvent, event: "comment.post_created", resource_id: article.id)
    assert event.data["mention_notification"] == nil
  end

  test "creating a shared Comment invalidates every current Article binding" do
    {community, article_view, _attrs, author} = mock_article(:post)
    {:ok, destination} = mock_community(author)
    article = Repo.get!(CMS.Model.Article, article_view.id)

    assert {:ok, _binding} =
             Repo.transact_result(fn ->
               CMS.Articles.BindingPersist.mirror(article, destination, Ecto.UUID.generate())
             end)

    command_id = Ecto.UUID.generate()

    assert {:ok, post} =
             CMS.FrontDesk.Article.locate_post_for_comment(
               %{
                 community: community.slug,
                 thread: :post,
                 inner_id: article_inner_id(article_view, community)
               },
               author
             )

    assert {:ok, _result} =
             CMS.Comments.create_published_post_comment(
               post,
               mock_comment("Shared comment"),
               author,
               command_id
             )

    event = Repo.get_by!(OutboxEvent, event: "comment.post_created", resource_id: article.id)
    contribution = GroupherServer.Analysis.Contribution.Model.UserContribute
    date = Helper.Datetime.today()
    refute Repo.get_by(contribution, user_id: author.id, date: date)
    cloudflare = Application.fetch_env(:groupher_server, PublicCache.Cloudflare)

    Application.put_env(:groupher_server, PublicCache.Cloudflare,
      zone_id: "test",
      api_token: "test",
      req_options: [plug: {Req.Test, __MODULE__}]
    )

    on_exit(fn ->
      case cloudflare do
        {:ok, config} -> Application.put_env(:groupher_server, PublicCache.Cloudflare, config)
        :error -> Application.delete_env(:groupher_server, PublicCache.Cloudflare)
      end
    end)

    caller = self()

    Req.Test.expect(__MODULE__, fn conn -> Plug.Conn.send_resp(conn, 503, "") end)

    Req.Test.expect(__MODULE__, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(caller, {:purged, Jason.decode!(body)["tags"]})
      Req.Test.json(conn, %{"success" => true})
    end)

    job = %Oban.Job{args: %{"event_id" => event.id}, attempt: 1, max_attempts: 5}

    assert {:error, {:cloudflare_rejected, 503}} =
             GroupherServer.Jobs.CMSOutboxComment.perform(job)

    assert Repo.reload!(event).status == :retrying
    assert Repo.reload!(event).projections_applied_at

    refute Repo.get_by(CMS.Model.CommunitySubscriber,
             community_id: community.id,
             user_id: author.id
           )

    assert Repo.get_by!(contribution, user_id: author.id, date: date).count == 1

    reviews =
      from(e in OutboxEvent,
        where: e.operation_ref == ^event.operation_ref and e.event == "cms.artiment_review",
        order_by: e.id,
        select: e.id
      )

    review_events = Repo.all(reviews)
    assert length(review_events) == 2

    assert {:ok, :pass} = GroupherServer.Jobs.CMSOutboxComment.perform(%{job | attempt: 2})
    assert Repo.reload!(event).status == :done
    assert {:ok, :pass} = GroupherServer.Jobs.CMSOutboxComment.perform(%{job | attempt: 3})
    assert Repo.all(reviews) == review_events

    refute Repo.get_by(CMS.Model.CommunitySubscriber,
             community_id: community.id,
             user_id: author.id
           )

    assert Repo.get_by!(contribution, user_id: author.id, date: date).count == 1
    assert_receive {:purged, tags}

    assert Enum.sort(tags) ==
             Enum.sort(
               for scope <- [community, destination] do
                 PublicCache.Tags.comments(
                   scope.slug,
                   :post,
                   article_inner_id(article_view, scope)
                 )
               end
             )
  end

  test "a held-review community keeps a new shared Post Comment visible and freezes both checks" do
    {community, article, _attrs, author} = mock_article(:post)
    {:ok, %{community: policy}} = ReviewBot.configs_for_target(community.id, :comment)

    frozen =
      policy
      |> ReviewBot.Model.ReviewBotConfig.changeset(%{
        review_mode: :ai_first,
        version: policy.version + 1
      })
      |> Repo.update!()

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        article_inner_id(article, community),
        mock_comment("shared Post"),
        author,
        Ecto.UUID.generate()
      )

    event = Repo.get_by!(OutboxEvent, event: "comment.post_created", resource_id: article.id)
    review_query = from(r in CMS.Model.ArtimentReview, where: r.comment_id == ^comment.id)
    refute Repo.exists?(review_query)

    frozen
    |> ReviewBot.Model.ReviewBotConfig.changeset(%{
      review_mode: :immediate,
      version: frozen.version + 1
    })
    |> Repo.update!()

    assert {:ok, :applied} = CMS.Comments.PostCreated.project(event)
    requests = Repo.all(review_query)
    assert {:ok, :already_applied} = CMS.Comments.PostCreated.project(event)
    assert Repo.all(review_query) == requests

    assert [
             %{"scope" => "system"},
             %{"scope" => scope, "review_mode" => "ai_first", "config_version" => version}
           ] =
             requests
             |> Enum.sort_by(&is_integer(&1.community_id))
             |> Enum.map(& &1.policy_snapshot)

    assert scope == "community:#{community.id}"
    assert version == frozen.version
    assert Enum.all?(requests, &(&1.payload["text"]["body"] =~ "shared Post"))
    assert Repo.get_by!(CommentLifecycle, comment_id: comment.id).state == :visible
    refute Repo.exists?(from(block in CommentReviewBlock, where: block.comment_id == ^comment.id))
    assert %{comments_count: 1} = Repo.get_by!(CMS.Model.ArticleStats, article_id: article.id)
  end

  test "delayed creation review cannot recreate a superseded comment version" do
    {community, post, _attrs, author} = mock_article(:post)

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               :post,
               post,
               mock_comment("old"),
               author,
               Ecto.UUID.generate()
             )

    event = Repo.get_by!(OutboxEvent, event: "comment.post_created", resource_id: post.id)
    version = event.data["review"]["body_version"]

    assert {:ok, _} =
             CMS.Comments.update_comment(
               %{comment | request_community_slug: community.slug},
               mock_comment("new"),
               version,
               author,
               Ecto.UUID.generate()
             )

    assert {:ok, :applied} = CMS.Comments.PostCreated.project(event)
    reviews = from(r in CMS.Model.ArtimentReview, where: r.comment_id == ^comment.id)
    refute Repo.exists?(where(reviews, [r], r.operation_ref == ^event.operation_ref))
    assert Repo.aggregate(reviews, :count) == 2
  end

  test "database rejects a Community ReviewBlock for an ordinary Comment" do
    {community, article, _attrs, author} = mock_article(:post)

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        article_inner_id(article, community),
        mock_comment("Global restriction only"),
        author,
        Ecto.UUID.generate()
      )

    lifecycle = Repo.get_by!(CommentLifecycle, comment_id: comment.id)

    assert {:ok, restriction} =
             Repo.transact_result(fn ->
               CMS.Comments.Lifecycle.apply_review_block(
                 lifecycle,
                 restriction_attrs(lifecycle, "platform", "global-only")
               )
             end)

    assert_raise Postgrex.Error, fn ->
      Repo.transaction(fn ->
        Repo.update_all(
          from(block in CommentReviewBlock, where: block.id == ^restriction.id),
          set: [community_id: community.id]
        )
      end)
    end
  end

  test "single Comment responses carry summaries and scoped pages filter actual reply rows" do
    {community, article, _article_attrs, parent_author} = mock_article(:post)
    {:ok, reply_author} = db_insert(:user)

    {:ok, parent} =
      CMS.Comments.create_comment(
        community,
        :post,
        article_inner_id(article, community),
        mock_comment("visible parent"),
        parent_author,
        Ecto.UUID.generate()
      )

    {:ok, reply} =
      CMS.Comments.reply_comment(
        parent,
        mock_comment("restricted reply"),
        reply_author,
        Ecto.UUID.generate()
      )

    lifecycle = Repo.get_by!(CommentLifecycle, comment_id: reply.id)

    assert {:ok, _restriction} =
             Repo.transaction(fn ->
               locked =
                 CommentLifecycle
                 |> where([row], row.id == ^lifecycle.id)
                 |> lock("FOR UPDATE")
                 |> Repo.one()

               case CMS.Comments.Lifecycle.apply_review_block(
                      locked,
                      restriction_attrs(lifecycle, "platform", "hidden-embedded-reply")
                    ) do
                 {:ok, restriction} -> restriction
                 {:error, reason} -> Repo.rollback(reason)
               end
             end)

    assert {:ok, parent} = CMS.front_desk_comment(parent.id, mode: :internal)
    assert {:ok, public_parent} = CMS.comment_view(parent)
    assert public_parent.replies == []

    assert {:ok, reply_author_parent} = CMS.comment_view(parent, reply_author)
    assert reply_author_parent.replies == []
    assert reply_author_parent.replies_count == 0

    assert {:ok, public_page} =
             CMS.Comments.page(
               :post,
               article.id,
               community.slug,
               %{},
               %{offset: %{page: 1, size: 20, config_revision: 0}},
               :replies
             )

    assert hd(public_page.entries).replies == []

    assert {:ok, author_page} =
             CMS.Comments.page(
               :post,
               article.id,
               community.slug,
               %{},
               %{offset: %{page: 1, size: 20, config_revision: 0}},
               :replies,
               reply_author
             )

    assert Enum.map(hd(author_page.entries).replies, & &1.id) == [reply.id]
  end

  test "only the author can read a Comment under a platform review restriction" do
    {community, article, _article_attrs, author} = mock_article(:post)
    inner_id = article_inner_id(article, community)

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        inner_id,
        mock_comment("review-restricted comment"),
        author,
        Ecto.UUID.generate()
      )

    path = %{
      article: %{community: community.slug, thread: :post, inner_id: inner_id},
      inner_id: comment.inner_id
    }

    lifecycle = Repo.get_by!(CommentLifecycle, comment_id: comment.id)

    operation_ref = Ecto.UUID.generate()

    assert {:ok, restriction} =
             Repo.transaction(fn ->
               locked =
                 CommentLifecycle
                 |> where([row], row.id == ^lifecycle.id)
                 |> lock("FOR UPDATE")
                 |> Repo.one()

               case CMS.Comments.Lifecycle.apply_review_block(
                      locked,
                      restriction_attrs(lifecycle, "platform", "manual-review", operation_ref)
                    ) do
                 {:ok, restriction} -> restriction
                 {:error, reason} -> Repo.rollback(reason)
               end
             end)

    assert %OutboxEvent{data: effect_data} =
             Repo.get_by!(OutboxEvent,
               event: "article.visibility_changed",
               resource_id: comment.article_id,
               operation_ref: operation_ref
             )

    assert effect_data["community_id"] == community.id
    assert effect_data["thread"] == "post"

    assert {:ok, %{comments_count: 0, comments_participants_count: 0}} =
             CMS.ArticleStats.fetch(:post, comment.article_id)

    assert {:ok, loaded} = CMS.FrontDesk.comment(path, author)
    assert loaded.id == comment.id

    {:ok, platform_reader_user} = db_insert(:user)

    Repo.insert!(
      GlobalPassport.changeset(%GlobalPassport{}, %{
        user_id: platform_reader_user.id,
        permissions: %{"review.platform.read" => true}
      })
    )

    assert {:ok, reviewer_loaded} = CMS.FrontDesk.comment(path, platform_reader_user)
    assert reviewer_loaded.id == comment.id

    {:ok, community_reader_user} = db_insert(:user)

    Repo.insert!(
      CommunityAdmin.changeset(%CommunityAdmin{}, %{
        user_id: community_reader_user.id,
        community_id: community.id,
        permissions: %{"review.read" => true}
      })
    )

    assert {:error, %ErrorCat.Error{reason: :not_exist}} =
             CMS.FrontDesk.comment(path, community_reader_user)

    assert {:error, %ErrorCat.Error{reason: :not_exist}} =
             CMS.FrontDesk.comment(path)

    assert {:ok, {:ok, :pass}} =
             Repo.transaction(fn ->
               locked =
                 CommentLifecycle
                 |> where([row], row.id == ^lifecycle.id)
                 |> lock("FOR UPDATE")
                 |> Repo.one()

               CMS.Comments.Lifecycle.end_review_blocks(
                 locked,
                 "platform",
                 [restriction.id],
                 Ecto.UUID.generate(),
                 "review_approved"
               )
             end)

    assert {:ok, %{comments_count: 1, comments_participants_count: 1}} =
             CMS.ArticleStats.fetch(:post, comment.article_id)

    assert {:ok, _loaded} = CMS.FrontDesk.comment(path)
    assert Repo.get!(CommentReviewBlock, restriction.id).version == 2
  end

  defp restriction_attrs(_lifecycle, scope_key, source_ref, operation_ref \\ Ecto.UUID.generate()) do
    %{
      operation_ref: operation_ref,
      scope_key: scope_key,
      type: :manual_hold,
      source_ref: source_ref,
      source: :human,
      applied_at: DateTime.utc_now(:second)
    }
  end
end
