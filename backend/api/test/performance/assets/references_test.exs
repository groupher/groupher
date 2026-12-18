Code.require_file("../support/sql_case.exs", __DIR__)

defmodule GroupherServer.Performance.AssetReferencesTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  alias GroupherServer.Performance
  alias Performance.SqlCase
  alias CMS.Model.{ArticleAssetRef, ArticleWorkingCopy}

  @moduletag :performance

  @tag scenario_case: "assets.reference/paged"
  test "measures a growing reference set with fixed manager page size and tenant scope" do
    {community, post, _, actor} = mock_article(:post)
    {other, _, _, _} = mock_article(:post)
    work = Repo.get_by!(ArticleWorkingCopy, article_id: post.id, scope_type: :default)

    manager =
      simu_conn(:user, actor,
        passport: %{
          global: %{is_root: false, permissions: %{}},
          communities: %{community.slug => %{permissions: %{"asset.upload" => true}}},
          community_permissions: %{}
        }
      )

    asset = asset(community, actor, "measured.png")
    decoy = asset(community, actor, "decoy.png")
    add_references(community, work, decoy, 51..55)

    add_references(community, work, asset, 1..10)
    measure_page(manager, community, post, asset, 10, 1)
    add_references(community, work, asset, 11..50)
    first = measure_page(manager, community, post, asset, 50, 1)
    next = measure_page(manager, community, post, asset, 50, 2)
    assert MapSet.disjoint?(MapSet.new(first), MapSet.new(next))

    variables = variables(community, asset, 1)
    assert query_error?(simu_conn(:guest), SqlCase.document("CommunityAssetRefs"), variables)

    assert query_error?(manager, SqlCase.document("CommunityAssetRefs"), %{
             variables
             | community: other.slug
           })
  end

  defp asset(community, actor, name) do
    {:ok, asset} =
      CMS.Assets.register_to_community(
        community,
        %{
          asset_type: :image,
          filename: name,
          mime_type: "image/png",
          url: "https://assets.groupher.test/" <> name,
          size_bytes: 1_000,
          width: 640,
          height: 360
        },
        actor,
        Ecto.UUID.generate()
      )

    asset
  end

  defp add_references(community, work, asset, positions) do
    Enum.each(positions, fn position ->
      %ArticleAssetRef{}
      |> ArticleAssetRef.changeset(%{
        working_copy_id: work.id,
        community_id: community.id,
        asset_id: asset.id,
        block_id: "scenario-#{position}",
        usage: :inline,
        position: position,
        source: asset.filename
      })
      |> Repo.insert!()
    end)
  end

  defp measure_page(conn, community, post, asset, population, page) do
    {data, sample} =
      SqlCase.request(conn, "CommunityAssetRefs", variables(community, asset, page))

    assert %{"entries" => entries, "pageInfo" => info} = data["communityAssetRefs"]
    assert info["totalCount"] == population and info["page"] == page
    assert info["hasNextPage"] == page * 10 < population
    assert info["hasPreviousPage"] == page > 1
    assert length(entries) == 10

    assert Enum.all?(entries, fn entry ->
             entry["articleId"] == to_string(post.id) and entry["source"] == asset.filename
           end)

    SqlCase.publish("assets.reference/paged", sample, %{
      identity: "asset-manager",
      population: population,
      page: page,
      size: 10
    })

    Enum.map(entries, & &1["blockId"])
  end

  defp variables(community, asset, page) do
    %{community: community.slug, assetId: asset.id, pagi: %{offset: %{page: page, size: 10}}}
  end
end
