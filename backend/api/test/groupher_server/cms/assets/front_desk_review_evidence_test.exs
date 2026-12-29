defmodule GroupherServer.Test.CMS.Assets.FrontDeskReviewEvidenceTest do
  @moduledoc """
  对照同一份原始正文的审核图片、结构候选和版本所属使用关系。
  """

  use GroupherServer.TestMate, async: false

  alias GroupherServer.CMS
  alias CMS.Artiment.BodyBag
  alias CMS.Assets.{BodyRefs, Refs}

  alias CMS.Model.{
    ArticleAssetRef,
    ArticlePublic,
    ArticleWorkingCopy,
    CommentBody,
    CommunityAsset
  }

  alias CMS.Review.Media

  test "同份 JSON 保留审核路径与正文节点的差集，按社区和有效状态核验" do
    {:ok, user} = db_insert(:user)
    {:ok, community} = mock_community(user)
    {:ok, other} = mock_community(user)
    image = asset(community, "inline")
    text = asset(community, "text")
    code = asset(community, "code")
    file = asset(community, "file", asset_type: :file)
    archived = asset(community, "archived", status: :archived)
    foreign = asset(other, "foreign")
    explicit = asset(community, "explicit")

    ast = [
      %{"type" => "p", "children" => [%{"text" => text.url}]},
      node("img", image),
      %{"type" => "code_block", "children" => [%{"text" => code.url}]},
      node("image", image),
      node("attachment", file),
      node("img", archived),
      node("img", foreign),
      %{"type" => "image", "assetPublicRef" => explicit.public_ref},
      %{"type" => "image", "url" => "https://external.example/photo.png"}
    ]

    json = Jason.encode!(ast)

    assert {:ok, %{asset_refs: candidates}} =
             CMS.FrontDesk.project(%BodyBag{json: json}, [:asset_refs])

    assert Enum.map(candidates, &{&1.public_ref, &1.usage, &1.path}) == [
             {image.public_ref, :inline, [1]},
             {image.public_ref, :inline, [3]},
             {file.public_ref, :attachment, [4]},
             {archived.public_ref, :inline, [5]},
             {foreign.public_ref, :inline, [6]},
             {explicit.public_ref, :inline, [7]}
           ]

    assert {:ok, refs} = BodyRefs.persisted_inputs(candidates)
    assert Enum.map(refs, & &1.position) == [1, 3, 4, 5, 6, 7]

    assert Enum.map(Media.comment_images(json, community.id), & &1.asset_id) == [
             text.id,
             image.id,
             code.id
           ]

    assert Enum.map(Media.comment_images(json, other.id), & &1.asset_id) == [foreign.id]

    assert Enum.map(Media.comment_images(json, [community.id, other.id]), & &1.asset_id) ==
             [text.id, image.id, code.id, foreign.id]

    body = %CommentBody{
      json: json,
      plain_text: "",
      version: 2,
      body_hash: "body-v2",
      project_selection: :full
    }

    assert {:ok, evidence} = Media.comment_evidence(body, community.id)
    assert evidence.version == 2
    assert evidence.body_hash == body.body_hash
    assert evidence.plain_text == ""
    assert evidence.images == Media.comment_images(json, community.id)
    refute Map.has_key?(evidence, :asset_refs)

    assert {:error, _} =
             Media.comment_evidence(%{body | project_selection: [:html]}, community.id)

    assert {:error, _} =
             Media.comment_evidence(%{body | project_selection: [:json, :version]}, community.id)

    assert {:error, _} = Media.comment_evidence(%{body | json: "[broken"}, community.id)
    assert {:error, _} = Media.comment_evidence(%{body | json: "[1]"}, community.id)
    assert {:error, _} = Media.comment_images(nil, community.id)

    assert {:error, _} = CMS.FrontDesk.project(%BodyBag{json: "[broken"}, [:asset_refs])
    assert {:error, _} = CMS.FrontDesk.project(%BodyBag{json: "[1]"}, [:asset_refs])
    assert {:ok, %{asset_refs: []}} = CMS.FrontDesk.project(%BodyBag{json: "[]"}, [:asset_refs])
  end

  test "审核签名要求资源当前有效且版本一致，同一批中任一项失效则整体失败" do
    {:ok, user} = db_insert(:user)
    {:ok, community} = mock_community(user)
    image = asset(community, "signed")
    archived = asset(community, "inactive", status: :archived)
    file = asset(community, "attachment", asset_type: :file)
    valid = %{"asset_id" => image.id, "immutable_version" => image.content_hash}

    assert {:ok, %{"images" => [%{asset_id: id}]}} =
             Media.attach_signed_urls(%{"images" => [valid]})

    assert id == image.id

    for invalid <- [
          %{valid | "immutable_version" => "sha256:other"},
          %{"asset_id" => archived.id, "immutable_version" => archived.content_hash},
          %{"asset_id" => file.id, "immutable_version" => file.content_hash}
        ] do
      assert {:error, _} = Media.attach_signed_urls(%{"images" => [valid, invalid]})
    end
  end

  test "审核只读取指定 Snapshot 的有效图片和封面，历史关系仍保留原用途" do
    {community, post, _, _} = mock_article(:post)
    public = Repo.get!(ArticlePublic, post.id)
    work = Repo.get_by!(ArticleWorkingCopy, article_id: post.id)
    image = asset(community, "snapshot")
    cover = asset(community, "cover")
    archived = asset(community, "inactive", status: :archived)
    file = asset(community, "file", asset_type: :file)
    draft = asset(community, "draft")

    for {asset, usage, position} <- [
          {image, :inline, 0},
          {cover, :cover, 1},
          {image, :inline, 2},
          {archived, :inline, 3},
          {file, :attachment, 4}
        ] do
      Repo.insert!(%ArticleAssetRef{
        community_id: community.id,
        asset_id: asset.id,
        snapshot_id: public.snapshot_id,
        usage: usage,
        position: position
      })
    end

    Repo.insert!(%ArticleAssetRef{
      community_id: community.id,
      asset_id: draft.id,
      working_copy_id: work.id,
      usage: :cover_dark,
      position: 0
    })

    assert Enum.map(Media.article_snapshot_images(public.snapshot_id), & &1.asset_id) ==
             [image.id, cover.id, image.id]

    assert Enum.map(Media.article_snapshot_images(public.snapshot_id, :all), & &1.asset_id) ==
             [image.id, cover.id, image.id, archived.id]

    assert Enum.map(Refs.snapshot_refs(public.snapshot_id), & &1.asset_id) ==
             [image.id, cover.id, image.id, archived.id, file.id]

    assert Enum.map(Refs.working_copy_refs(work.id), & &1.asset_id) == [draft.id]
  end

  test "结构错误和跨社区资源均回滚，保留旧 WorkingCopy 引用" do
    {community, post, _, owner} = mock_article(:post)
    {:ok, other} = mock_community(owner)
    work = Repo.get_by!(ArticleWorkingCopy, article_id: post.id) |> Repo.preload(:body)
    local = asset(community, "existing")
    foreign = asset(other, "outside")

    original =
      Repo.insert!(%ArticleAssetRef{
        community_id: community.id,
        asset_id: local.id,
        working_copy_id: work.id,
        usage: :inline,
        position: 0
      })

    for json <- ["[invalid", "[1]", Jason.encode!([node("image", foreign)])] do
      invalid = %{work | body: %{work.body | json: json}}

      assert {:error, _} =
               Repo.transact_result(fn ->
                 Refs.sync_working_copy_refs(community, post, invalid, %{}, owner)
               end)

      assert [retained] = Refs.working_copy_refs(work.id)
      assert retained.id == original.id
      assert retained.asset_id == local.id
    end
  end

  defp node(type, asset), do: %{"type" => type, "url" => asset.url}

  defp asset(community, name, opts \\ []) do
    ref = "asset_f4_" <> name

    attrs = %{
      community_id: community.id,
      public_ref: ref,
      url: "https://assets.example/a/#{ref}/original",
      size_bytes: 1_024,
      mime_type: "image/png",
      asset_type: :image,
      status: :active,
      storage: "r2",
      storage_key: "communities/#{community.id}/#{ref}/original",
      content_hash: "sha256:" <> ref
    }

    %CommunityAsset{}
    |> CommunityAsset.changeset(Map.merge(attrs, Map.new(opts)))
    |> Repo.insert!()
  end
end
