defmodule GroupherServer.Test.CMS.RequestDetailTest do
  @moduledoc "单个请求详情与来源定位的领域门面核验。"

  use GroupherServer.TestMate, async: false

  alias GroupherServer.CMS
  alias CMS.Articles.CoAuthors.Commands.CreateRequest
  alias CMS.Communities.Admins.Requests.Commands.Create
  alias CMS.Model.{Article, ArticleBinding, CommunityAdmin}

  test "社区请求归属和当前查看人分别核验" do
    {:ok, owner} = db_insert(:user)
    {:ok, subject} = db_insert(:user)
    {:ok, outsider} = db_insert(:user)
    {:ok, non_lord} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    admin = Repo.get_by!(CommunityAdmin, community_id: community.id, user_id: owner.id)
    admin |> Ecto.Changeset.change(is_lord: true) |> Repo.update!()
    {:ok, request} = Create.execute(community, subject, :invite, %{}, owner, Ecto.UUID.generate())

    assert {:ok, community.id} == CMS.community_admin_request_scope(request.id, community.slug)
    assert {:error, :invalid_community} = CMS.community_admin_request_scope(request.id, "wrong")

    assert {:error, :permission_denied} =
             CMS.community_admin_request_detail(request.id, community.id + 1, subject)

    assert {:error, :permission_denied} =
             CMS.community_admin_request_detail(request.id, community.id, outsider)

    %CommunityAdmin{}
    |> CommunityAdmin.changeset(%{
      community_id: community.id,
      user_id: non_lord.id,
      permissions: %{"review.read" => true}
    })
    |> Repo.insert!()

    assert {:error, :permission_denied} =
             CMS.community_admin_request_detail(request.id, community.id, non_lord)

    Repo.update!(Ecto.Changeset.change(admin, user_id: outsider.id))
    assert {:ok, false} = CMS.check_community_admin_management_access(community.ref, owner)
    assert {:ok, true} = CMS.check_community_admin_management_access(community.ref, outsider)

    for viewer <- [subject, owner, outsider] do
      assert {:ok, %{id: id}} =
               CMS.community_admin_request_detail(request.id, community.id, viewer)

      assert id == request.id
    end

    Repo.update!(Ecto.Changeset.change(Repo.get!(CommunityAdmin, admin.id), is_lord: false))

    assert {:error, :permission_denied} =
             CMS.community_admin_request_detail(request.id, community.id, outsider)
  end

  test "共同作者请求须与原文章一致，解绑后请求身份不能绕过资源权限" do
    {community, post, _, owner} = mock_article(:post)
    article = Repo.get!(Article, post.id)
    {:ok, subject} = db_insert(:user)
    {:ok, outsider} = db_insert(:user)

    {:ok, request} =
      CreateRequest.execute(
        article,
        subject,
        :invite,
        %{"article.read_draft" => true},
        owner,
        Ecto.UUID.generate()
      )

    assert {:ok, :shared} = CMS.article_co_author_request_scope(request.id, article.id)

    assert {:error, :invalid_article_co_author_request} =
             CMS.article_co_author_request_scope(request.id, Ecto.UUID.generate())

    assert {:ok, _} = CMS.article_co_author_request_detail(request.id, owner)
    assert {:ok, _} = CMS.article_co_author_request_detail(request.id, subject)

    assert {:error, :permission_denied} =
             CMS.article_co_author_request_detail(request.id, outsider)

    Repo.delete!(Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id))

    assert {:error, :permission_denied} =
             CMS.article_co_author_request_detail(request.id, subject)
  end
end
