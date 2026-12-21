defmodule GroupherServer.Test.CMS.Interactions.MemberPreviewsTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, PublicCache, Repo}

  alias CMS.Interactions.{
    MemberPreviews,
    Model.ConsumerProgress,
    Model.InteractionEvent,
    Model.MemberPreview,
    Projection.AsyncStats
  }

  alias CMS.Interactions.Consumers.Publications
  alias CMS.Model.ArticleBinding
  alias CMS.Outbox.{InteractionDispatcher, InteractionProgress}

  setup do
    :ok = GroupherServer.Test.InteractionCacheFixture.configure!(self())
    :ok
  end

  test "二十次有效变化合并请求代次，重放和同值操作不新增请求" do
    {_community, article, _, actor} = mock_article(:post)
    first = Ecto.UUID.generate()
    assert {:ok, _} = CMS.Interactions.upvote(article, actor, first)

    for n <- 2..20 do
      outcome =
        if rem(n, 2) == 0,
          do: CMS.Interactions.undo_upvote(article, actor, Ecto.UUID.generate()),
          else: CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())

      assert {:ok, %{reaction_outcome: :changed}} = outcome
    end

    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 20
    assert %{requested: 1, applied: 0} = progress("article", article.id)
    assert {:ok, _} = MemberPreviews.run()
    assert %{requested: 1, applied: 1} = progress("article", article.id)
    assert %{members: [], revision: 1} = preview(:article_id, article.id)
    assert {:ok, _} = CMS.Interactions.upvote(article, actor, first)

    assert {:ok, %{reaction_outcome: :unchanged}} =
             CMS.Interactions.undo_upvote(article, actor, Ecto.UUID.generate())

    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert %{requested: 1, applied: 1} = progress("article", article.id)
  end

  test "集合发布八个同维度目标且各自保留已发布代次" do
    {community, first, _, actor} = mock_article(:post)
    articles = [first | for(_ <- 1..7, do: elem(mock_article(:post, community, actor), 1))]

    for article <- articles do
      assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
    end

    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, _} = MemberPreviews.run()

    for article <- articles do
      assert %{requested: 1, applied: 1} = progress("article", article.id)
      assert %{members: [id], revision: 1} = preview(:article_id, article.id)
      assert id == actor.id
      assert {:ok, _} = MemberPreviews.schedule(article.id, {"article", "upvote", "fixed"})
    end

    assert {:ok, _} = MemberPreviews.run()

    for article <- articles do
      assert %{requested: 2, applied: 2} = progress("article", article.id)
      assert %{revision: 1} = preview(:article_id, article.id)
    end
  end

  test "失去旧任务后租约恢复，迟到领取不能覆盖新代次" do
    {_, article, _, actor} = mock_article(:post)
    assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 1
    assert {:ok, claims} = InteractionProgress.claim("preview")
    claim = Enum.find(claims, &(&1.target_ref == to_string(article.id)))

    Repo.update!(
      Ecto.Changeset.change(claim,
        lease_until: DateTime.add(DateTime.utc_now(:second), -1, :second)
      )
    )

    assert {:ok, _} = CMS.Interactions.undo_upvote(article, actor, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 2
    assert {:ok, _} = MemberPreviews.run()
    assert {:error, _} = Repo.transact_result(fn -> InteractionProgress.lock(claim) end)

    assert %{requested: 2, applied: 2, claim_generation: generation} =
             progress("article", article.id)

    assert generation > claim.claim_generation
    assert %{members: [id], revision: 1} = preview(:article_id, article.id)
    assert id == actor.id
  end

  test "资料修改后读取当前用户资料，成员顺序和统计代次独立保持" do
    {_, article, _, actor} = mock_article(:post)
    assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
    publish()
    before = CMS.Interactions.public_state(article)

    assert {:ok, updated} =
             Accounts.Profiles.update_profile(actor, %{nickname: "Updated preview profile"})

    after_edit = CMS.Interactions.public_state(article)
    assert after_edit.interaction_revision == before.interaction_revision
    assert after_edit.upvote_preview_revision == before.upvote_preview_revision
    assert [member] = after_edit.latest_upvoted_users
    assert member.id == actor.id
    assert member.nickname == updated.nickname
  end

  test "删除目标终止已领取预览，不允许迟到任务重新发布" do
    {community, article, _, actor} = mock_article(:post)

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        article.inner_id,
        mock_comment(),
        actor,
        Ecto.UUID.generate()
      )

    assert {:ok, _} = CMS.Interactions.upvote(comment, actor, Ecto.UUID.generate())
    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 1
    assert {:ok, claims} = InteractionProgress.claim("preview")
    claim = Enum.find(claims, &(&1.target_ref == to_string(comment.id)))
    assert {:ok, _} = CMS.Comments.delete_comment(comment, actor, Ecto.UUID.generate())
    assert {:error, _} = Repo.transact_result(fn -> InteractionProgress.lock(claim) end)
    assert %{status: :terminated} = progress("comment", comment.id)
    refute preview(:comment_id, comment.id)
  end

  test "共享 Doc 和评论的 pending 与发布均覆盖各绑定缓存范围" do
    {community, doc, _, actor} = mock_article(:doc)
    {:ok, mirror} = mock_community(actor)
    original = Repo.get_by!(ArticleBinding, article_id: doc.id)
    mirrored = GroupherServer.Test.DocsPublicReadFixture.publish_peer(doc, mirror)

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :doc,
        doc.inner_id,
        mock_comment(),
        actor,
        Ecto.UUID.generate()
      )

    for {target, type, event} <- [
          {doc, "article", :article_content_changed},
          {comment, "comment", :comments_content_changed}
        ] do
      expected =
        Enum.flat_map([{community, original}, {mirror, mirrored}], fn {scope, binding} ->
          {:ok, tags} =
            PublicCache.scope_tags(event, %{
              community: scope.slug,
              thread: :doc,
              inner_id: binding.inner_id
            })

          tags
        end)
        |> MapSet.new()

      assert {:ok, _} = CMS.Interactions.upvote(target, actor, Ecto.UUID.generate())
      assert {:ok, count} = InteractionDispatcher.dispatch()
      assert count >= 1
      flush_cache(target.id)
      assert MapSet.subset?(expected, MapSet.new(purge_tags([])))
      assert {:ok, _} = MemberPreviews.run()
      flush_cache(target.id)
      assert MapSet.subset?(expected, MapSet.new(purge_tags([])))

      assert %{requested: 2, applied: 2} =
               Repo.get_by!(ConsumerProgress,
                 consumer: "cache",
                 scope_ref: "preview",
                 target_type: type,
                 target_ref: to_string(target.id),
                 type: "upvote"
               )
    end
  end

  test "写入与发布回滚都保留正确的 Fact、代次和缓存请求" do
    {_, article, _, actor} = mock_article(:post)

    assert {:error, :abort} =
             Repo.transact_result(fn ->
               assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
               {:error, :abort}
             end)

    refute Repo.get_by(InteractionEvent, article_ref: article.id)
    refute Repo.get_by(CMS.Model.ArticleUpvote, article_id: article.id, user_id: actor.id)
    assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 1
    initial = progress("article", article.id)

    assert {:error, :abort} =
             Repo.transact_result(fn ->
               assert {:ok, _} = MemberPreviews.run()
               {:error, :abort}
             end)

    refute preview(:article_id, article.id)
    assert progress("article", article.id) == initial
    assert {:ok, _} = MemberPreviews.run()
    assert %{revision: 1} = preview(:article_id, article.id)
    assert %{requested: 1, applied: 1} = progress("article", article.id)
  end

  test "维护修复按当前 Fact 恢复成员，不必新增用户动作" do
    {_, article, _, actor} = mock_article(:post)
    assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
    publish()
    before = preview(:article_id, article.id)
    Repo.update!(Ecto.Changeset.change(before, members: []))
    assert {:ok, _} = MemberPreviews.schedule(article.id, {"article", "upvote", "fixed"})
    assert {:ok, _} = MemberPreviews.run()
    assert %{members: [id], revision: 2} = preview(:article_id, article.id)
    assert id == actor.id
    assert {:ok, []} = MemberPreviews.run()
  end

  defp publish do
    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, _} = AsyncStats.run()
    assert {:ok, _} = MemberPreviews.run()
  end

  defp progress(type, id) do
    Repo.get_by!(ConsumerProgress,
      consumer: "preview",
      target_type: type,
      target_ref: to_string(id),
      type: "upvote"
    )
  end

  defp preview(target, id), do: Repo.get_by(MemberPreview, [{target, id}, type: "upvote"])

  defp flush_cache(target_id) do
    for _ <- 1..8 do
      assert {:ok, _} = Publications.run(:cache)
    end

    refute Repo.exists?(
             from(p in ConsumerProgress,
               where:
                 p.target_ref == ^to_string(target_id) and p.consumer == "cache" and
                   p.requested > p.applied
             )
           )
  end

  defp purge_tags(tags) do
    receive do
      {:interaction_cache_tags, next} -> purge_tags(tags ++ next)
    after
      0 -> tags
    end
  end
end
