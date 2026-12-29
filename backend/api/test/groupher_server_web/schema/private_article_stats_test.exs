defmodule GroupherServer.TestWeb.Schema.PrivateArticleStatsTest do
  @moduledoc "以实际 GraphQL 身份核对私有统计与公开读取边界。"
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, Performance}
  alias Performance.SqlCapture
  alias GroupherServerWeb.Schema

  @query """
  query Stats($community: String!, $ids: [ID!]!) {
    articleStats(community: $community, thread: POST, innerIds: $ids) {
      community innerId views viewsRevision
    }
  }
  """

  test "成员可读真实计数，撤销后拒绝，公开入口不借用成员权限" do
    {:ok, owner} = db_insert(:user)
    {:ok, reader} = db_insert(:user)
    {:ok, outsider} = db_insert(:user)
    {:ok, site} = mock_community(owner)
    params = %{action: :private, user_id: 0, member_id: 0, boundary: 0}

    assert {:ok, %{boundary: 1}} =
             CMS.update_private_membership(site, owner, Ecto.UUID.generate(), params)

    grant = %{params | action: :grant, user_id: reader.id, boundary: 1}

    assert {:ok, %{boundary: 2, receipt: %{"member_id" => member_id}}} =
             CMS.update_private_membership(site, owner, Ecto.UUID.generate(), grant)

    attrs = mock_attrs(:post, %{community_id: site.id, author: %{user: owner}})

    attrs =
      attrs |> Map.delete(:body) |> Map.put(:body_bag, mock_body_bag(mock_rich_text("private")))

    assert {:ok, %{article: article}} =
             CMS.Articles.create_and_publish_article(site, :post, attrs, owner,
               command_id: Ecto.UUID.generate()
             )

    assert {:ok, _} = CMS.ArticleStats.increment_views(:post, article.id)
    assert {:ok, stats} = CMS.ArticleStats.increment_views(:post, article.id)
    assert stats.views > 0

    binding =
      Repo.get_by!(CMS.Model.ArticleBinding, article_id: article.id, community_id: site.id)

    id = to_string(binding.inner_id)
    variables = %{"community" => site.slug, "ids" => [id, id, "987654321"]}
    assert {:error, _} = CMS.ArticleStats.read_public(site.slug, :post, [id])
    assert {:ok, %{errors: [_ | _]}} = Absinthe.run(@query, Schema, variables: variables)

    assert {:ok, %{errors: [_ | _]}} =
             Absinthe.run(@query, Schema, variables: variables, context: %{cur_user: outsider})

    {{:ok, %{data: %{"articleStats" => [row]}}}, capture} =
      SqlCapture.capture(article.id, "私有成员统计", fn ->
        Absinthe.run(@query, Schema, variables: variables, context: %{cur_user: reader})
      end)

    assert Enum.all?(capture.queries, &(&1.verb == "SELECT"))
    IO.inspect(SqlCapture.counts(capture.queries), label: "私有成员统计 SQL")

    assert row == %{
             "community" => site.slug,
             "innerId" => id,
             "views" => stats.views,
             "viewsRevision" => stats.views_revision
           }

    revoked = %{grant | action: :revoke, member_id: member_id, boundary: 2}

    assert {:ok, %{boundary: 3}} =
             CMS.update_private_membership(site, owner, Ecto.UUID.generate(), revoked)

    assert {:ok, %{errors: [_ | _]}} =
             Absinthe.run(@query, Schema, variables: variables, context: %{cur_user: reader})
  end
end
