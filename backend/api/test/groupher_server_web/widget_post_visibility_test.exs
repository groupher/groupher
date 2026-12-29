defmodule GroupherServerWeb.WidgetPostVisibilityTest do
  use GroupherServer.TestMate, async: false
  import Ecto.Query

  alias GroupherServer.CMS
  alias CMS.Model.{Article, ArticleBinding, CommunityAdmin, PostState}

  setup do
    {community, _, _, lord} = mock_article(:post)
    {:ok, user} = db_insert(:user)
    origin = "https://customer.example"

    {:ok, installation} =
      CMS.save_widget_installation(community, lord, %{allowed_origins: [origin], enabled: true})

    {:ok, widget} = CMS.resolve_widget_installation(installation.public_id, origin)

    source = %{
      public_id: installation.public_id,
      widget_id: widget.id,
      origin: origin,
      path: "/cart"
    }

    attrs = %{
      body_bag:
        mock_body_bag(
          Jason.encode!([%{type: "p", children: [%{text: "Restricted feedback details"}]}])
        )
    }

    create = fn command, input ->
      CMS.Articles.create_and_publish_article(community, :post, attrs, user,
        command_id: command,
        widget_submission: Map.merge(source, input)
      )
    end

    %{community: community, lord: lord, user: user, create: create}
  end

  test "private feedback and its public status only reach the original Community's administrators",
       ctx do
    command = Ecto.UUID.generate()

    item = %{
      "id" => "point",
      "note" => "Private screenshot note",
      "anchor" => %{"type" => "point"},
      "visibility" => "inherit"
    }

    params = %{category: "qa", visibility: "admins_only", annotations: [item]}
    assert {:ok, %{article: post}} = ctx.create.(command, params)
    assert {:ok, %{article: replay}} = ctx.create.(command, params)
    assert replay.id == post.id
    assert {:error, _} = ctx.create.(command, %{params | visibility: "public"})
    assert Repo.get_by!(PostState, article_id: post.id).cat == :qa
    binding = Repo.get_by!(ArticleBinding, article_id: post.id)
    path = %{community: ctx.community.slug, thread: :post, inner_id: binding.inner_id}
    scope = CMS.Gate.Context.Scope.Article.public(:post)

    listed? = fn actor ->
      Article
      |> CMS.Gate.scope(actor, :list, scope)
      |> where([a], a.id == ^post.id)
      |> Repo.exists?()
    end

    for reader <- [nil, ctx.user] do
      refute listed?.(reader)
      assert {:error, _} = CMS.FrontDesk.article(path, reader)
    end

    assert listed?.(ctx.lord)
    assert {:ok, %{id: id}} = CMS.FrontDesk.article(path, ctx.lord)
    assert id == post.id

    assert {:error, _} =
             CMS.FrontDesk.artiment_status(ctx.community.slug, %{
               type: :post,
               article_inner_id: binding.inner_id
             })

    assert {:ok, []} = CMS.Widgets.Discussion.annotations(post.id, ctx.community.id, ctx.user)

    assert {:ok, [%{note: "Private screenshot note"}]} =
             CMS.Widgets.Discussion.annotations(post.id, ctx.community.id, ctx.lord)

    {other, _, _, other_admin} = mock_article(:post)

    mirror =
      %ArticleBinding{}
      |> ArticleBinding.changeset(%{article_id: post.id, community_id: other.id, inner_id: 999})
      |> Repo.insert!()

    mirror_path = %{community: other.slug, thread: :post, inner_id: mirror.inner_id}
    assert {:error, _} = CMS.FrontDesk.article(mirror_path, other_admin)
    assert {:error, _} = CMS.FrontDesk.article(mirror_path, ctx.lord)
    assert {:ok, []} = CMS.Widgets.Discussion.annotations(post.id, other.id, other_admin)

    post = %{post | community: ctx.community}

    assert {:error, _} =
             CMS.Comments.create_comment(
               :post,
               post,
               mock_comment("Unauthorized"),
               ctx.user,
               Ecto.UUID.generate()
             )

    assert {:ok, _} =
             CMS.Comments.create_comment(
               :post,
               post,
               mock_comment("Internal reply"),
               ctx.lord,
               Ecto.UUID.generate()
             )

    Repo.delete!(
      Repo.get_by!(CommunityAdmin, community_id: ctx.community.id, user_id: ctx.lord.id)
    )

    refute listed?.(ctx.lord)
    assert {:error, _} = CMS.FrontDesk.article(path, ctx.lord)
  end

  test "invalid audience fails closed", ctx do
    assert {:error, :invalid_widget_visibility} =
             ctx.create.(Ecto.UUID.generate(), %{category: "idea", visibility: "typo"})
  end

  for {category, cat} <- [
        {"idea", :idea},
        {"qa", :qa},
        {"bug", :bug},
        {"discussion", :discussion},
        {"other", nil},
        {"feature", :idea}
      ] do
    @category category
    @cat cat
    test "category #{category} publishes a public Post by default", ctx do
      assert {:ok, %{article: post}} = ctx.create.(Ecto.UUID.generate(), %{category: @category})
      assert post.visibility == :public
      assert Repo.get_by!(PostState, article_id: post.id).cat == @cat
    end
  end
end
