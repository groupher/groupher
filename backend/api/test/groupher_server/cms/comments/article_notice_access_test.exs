defmodule GroupherServer.Test.CMS.Comments.ArticleNoticeAccessTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, Messaging, Repo}
  alias CMS.Comments.DocNoticeAccess
  alias CMS.Model.{ArticleBindingTrash, BindingInstance}
  alias Messaging.NotificationSnapshot

  for thread <- [:blog, :changelog] do
    test "#{thread} 原绑定隐藏时详情拒绝，恢复使旧隐藏依赖失效" do
      thread = unquote(thread)
      {community, article, _, actor} = mock_article(thread)
      {:ok, viewer} = db_insert(:user)

      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          thread,
          article_inner_id(article, community),
          mock_comment(),
          actor,
          Ecto.UUID.generate()
        )

      scope = Repo.get_by!(BindingInstance, article_id: article.id, community_id: community.id)

      fact = %{
        notice_id: 1,
        comment_id: comment.id,
        article_ref: article.id,
        actor_id: actor.id,
        scope_ref: scope.id,
        physical_binding_id: scope.physical_binding_id,
        community_ref: scope.community_ref
      }

      assert {:ok, %{url: url}} = detail(viewer, fact, thread)

      assert url ==
               "/#{community.slug}/#{thread}/#{article_inner_id(article, community)}#comment-#{comment.inner_id}"

      assert {:error, :unavailable} =
               detail(
                 viewer,
                 %{fact | physical_binding_id: scope.physical_binding_id + 1},
                 thread
               )

      trash =
        %ArticleBindingTrash{}
        |> ArticleBindingTrash.changeset(%{
          community_id: community.id,
          article_id: article.id,
          binding_id: scope.physical_binding_id,
          actor_id: actor.id,
          hidden_at: DateTime.utc_now(:second)
        })
        |> Repo.insert!()

      assert {:ok, :current} = NotificationSnapshot.verify_binding_visibility(%{scope.id => 2})
      assert {:error, :unavailable} = detail(viewer, fact, thread)
      Repo.delete!(trash)

      assert {:error, :stale_scan} =
               NotificationSnapshot.verify_binding_visibility(%{scope.id => 2})

      assert {:ok, %{url: ^url}} = detail(viewer, fact, thread)
    end
  end

  defp detail(viewer, fact, thread) do
    Repo.transact_result(fn -> DocNoticeAccess.detail(viewer, fact, thread) end)
  end
end
