Code.require_file("seed_helper.exs", __DIR__)

defmodule GroupherServer.Seed.CoAuthorTest do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.CMS
  alias GroupherServer.Repo
  alias GroupherServer.CMS.Model.Article
  alias GroupherServer.CMS.Model.ArticleCoAuthor
  alias GroupherServer.CMS.Model.ArticleCoAuthorEvent
  alias GroupherServer.CMS.Model.ArticleCoAuthorRequest
  alias GroupherServer.CMS.Model.Author
  alias GroupherServer.LocalTestUsers.Grants
  import GroupherServer.Seed.TestSupport, only: [register: 2]

  @permissions %{"article.read_draft" => true, "article.update" => true}

  test "co-author setup records real request, membership, event and scoped permission facts" do
    {_community, public, _, owner} = mock_article(:post)
    {:ok, subject} = db_insert(:user)
    register(owner, "owner")
    register(subject, "editor")
    article = Repo.get!(Article, public.id) |> Repo.preload(:author)

    input = %{
      "alias" => "editor",
      "by" => "owner",
      "article" => article.id,
      "permissions" => @permissions
    }

    assert {:ok, _} = Repo.transact_result(fn -> Grants.configure("fixture-test", input) end)

    request =
      Repo.get_by!(ArticleCoAuthorRequest, article_id: article.id, subject_user_id: subject.id)

    assert request.status == :decided and request.decision == :accept
    author = Repo.get_by!(Author, user_id: subject.id)
    member = Repo.get_by!(ArticleCoAuthor, article_id: article.id, author_id: author.id)
    assert member.permissions == @permissions

    assert {:ok, [%{member_id: member_id, article_id: article_id, revision: revision}]} =
             CMS.list_own_article_co_author_memberships(subject)

    assert {member_id, article_id, revision} == {member.id, article.id, member.revision}
    {:ok, outsider} = db_insert(:user)
    assert {:ok, []} = CMS.list_own_article_co_author_memberships(outsider)

    assert Repo.get_by(ArticleCoAuthorEvent,
             article_id: article.id,
             member_id: member.id,
             type: :join
           )

    assert {:ok, scope} = CMS.Gate.PassportAccess.article_scope(subject, article)
    assert {:ok, true} = GroupherServer.Passport.allowed?(subject, scope, "article.update")
    assert {:ok, false} = GroupherServer.Passport.allowed?(subject, scope, "article.publish")

    assert {:error, :permission_dependency_missing} =
             Repo.transact_result(fn ->
               Grants.configure("fixture-test", %{
                 input
                 | "permissions" => %{"article.update" => true}
               })
             end)

    assert Repo.get!(ArticleCoAuthor, member.id).permissions == @permissions
  end

  test "pending co-author setup leaves permission facts unchanged until acceptance" do
    {_community, public, _, owner} = mock_article(:post)
    {:ok, subject} = db_insert(:user)
    register(owner, "owner")
    register(subject, "editor")

    input = %{
      "alias" => "editor",
      "by" => "owner",
      "article" => public.id,
      "permissions" => @permissions,
      "pending" => true
    }

    assert {:ok, %{status: "pending"}} =
             Repo.transact_result(fn -> Grants.configure("fixture-test", input) end)

    request =
      Repo.get_by!(ArticleCoAuthorRequest, article_id: public.id, subject_user_id: subject.id)

    assert request.status == :pending
    refute Repo.get_by(Author, user_id: subject.id)
    assert {:ok, [%{id: request_id}]} = CMS.list_own_pending_article_co_author_requests(owner)
    assert request_id == request.id
    assert {:ok, [%{id: ^request_id}]} = CMS.list_own_pending_article_co_author_requests(subject)
    {:ok, outsider} = db_insert(:user)
    assert {:ok, []} = CMS.list_own_pending_article_co_author_requests(outsider)
    assert {:ok, %{pending_requests: 1}} = GroupherServer.Seed.Cleanup.Run.report("fixture-test")
  end
end
