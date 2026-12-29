defmodule GroupherServer.Test.CMS.Comments.DocNoticeAccessTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, Performance, Repo}
  alias Performance.SqlCapture
  alias CMS.Comments.DocNoticeAccess
  alias CMS.Model.{BindingInstance, CommentLifecycle}

  test "原 Doc 评论可定位，缺失讨论隐藏，错误原绑定拒绝" do
    {community, doc, _, actor} = mock_article(:doc)
    {:ok, viewer} = db_insert(:user)

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               community,
               :doc,
               article_inner_id(doc, community),
               mock_comment(),
               actor,
               Ecto.UUID.generate()
             )

    scope = Repo.get_by!(BindingInstance, article_id: doc.id, community_id: community.id)

    fact = %{
      notice_id: 1,
      comment_id: comment.id,
      article_ref: doc.id,
      actor_id: actor.id,
      scope_ref: scope.id,
      physical_binding_id: scope.physical_binding_id,
      community_ref: scope.community_ref
    }

    missing = %{fact | notice_id: 2, comment_id: comment.id + 100_000}

    {result, metrics} =
      SqlCapture.capture("doc-inbox", "read", fn -> visible(viewer, [fact, missing]) end)

    assert {:ok, visible, proof} = result

    IO.inspect({SqlCapture.counts(metrics.queries)["select-count"], metrics.elapsedUs},
      label: "Doc read SQL"
    )

    assert visible == MapSet.new([1])
    assert Map.keys(proof[1]) == [to_string(community.id)]
    assert {:ok, %{url: url}} = detail(viewer, fact)
    assert String.starts_with?(url, "/#{community.slug}/doc/#{article_inner_id(doc, community)}/")
    assert String.ends_with?(url, "#comment-#{comment.inner_id}")
    assert {:error, :unavailable} = detail(viewer, missing)

    assert {:error, :unavailable} =
             visible(viewer, [%{fact | physical_binding_id: scope.physical_binding_id + 1}])

    assert {:ok, _} = CMS.Comments.delete_comment(comment, actor, Ecto.UUID.generate())
    assert {:ok, visible, _} = visible(viewer, [fact])
    assert Enum.empty?(visible)
    assert {:error, :unavailable} = detail(viewer, fact)
  end

  test "待公开的 Doc 评论不给原收件人标题或定位" do
    {community, doc, _, actor} = mock_article(:doc)
    {:ok, viewer} = db_insert(:user)

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :doc,
        article_inner_id(doc, community),
        mock_comment(),
        actor,
        Ecto.UUID.generate()
      )

    scope = Repo.get_by!(BindingInstance, article_id: doc.id, community_id: community.id)

    fact = %{
      notice_id: 1,
      comment_id: comment.id,
      article_ref: doc.id,
      actor_id: actor.id,
      scope_ref: scope.id,
      physical_binding_id: scope.physical_binding_id,
      community_ref: scope.community_ref
    }

    assert {:ok, _} =
             Repo.transact_result(fn ->
               lifecycle = Repo.get_by!(CommentLifecycle, comment_id: comment.id)

               CMS.Comments.Lifecycle.apply_review_block(lifecycle, %{
                 operation_ref: Ecto.UUID.generate(),
                 scope_key: "community:#{community.id}",
                 type: :manual_hold,
                 source_ref: "doc-notice",
                 source: :human,
                 applied_at: DateTime.utc_now(:second)
               })
             end)

    assert {:ok, visible, _} = visible(viewer, [fact])
    assert Enum.empty?(visible)
    assert {:error, :unavailable} = detail(viewer, fact)
  end

  defp visible(viewer, facts) do
    {:ok, result} = Repo.transaction(fn -> DocNoticeAccess.visible(viewer, facts) end)
    result
  end

  defp detail(viewer, fact) do
    Repo.transact_result(fn -> DocNoticeAccess.detail(viewer, fact) end)
  end
end
