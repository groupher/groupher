defmodule GroupherServer.CMS.Import.Export.Images do
  @moduledoc """
  只导出当前正文声明并由同一版本持有的私有原图。

      正文图片引用 -> 版本归属核验 -> 原图和包内路径
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Assets.{BodyRefs, DocImageRead}
  alias CMS.Model.{ArticleAssetRef, CommunityAsset, DocsTreeNode}

  def references(site, documents) do
    Enum.reduce_while(documents, {:ok, %{}}, fn {id, document}, {:ok, acc} ->
      with {:ok, ast} <- Jason.decode(document.json),
           {:ok, refs} <- BodyRefs.candidates(ast),
           {:ok, images} <- bindings(site, id, document.owner, refs) do
        {:cont, {:ok, Map.merge(acc, images)}}
      else
        {:error, reason} when is_atom(reason) -> {:halt, {:error, reason}}
        _ -> {:halt, {:error, :export_blocked}}
      end
    end)
  end

  defp bindings(_, _, _, []), do: {:ok, %{}}

  defp bindings(site, id, {field, owner_id}, refs) do
    refs
    |> Enum.uniq_by(& &1.public_ref)
    |> Enum.reduce_while({:ok, %{}}, fn ref, {:ok, acc} ->
      query =
        from(r in ArticleAssetRef,
          join: a in CommunityAsset,
          on: a.id == r.asset_id and a.community_id == r.community_id,
          where:
            field(r, ^field) == ^owner_id and r.community_id == ^site.id and
              r.usage == :inline and r.source == "plate" and r.block_type == "img" and
              a.public_ref == ^ref.public_ref,
          distinct: true,
          select: a
        )

      with "img" <- ref.block_type,
           %CommunityAsset{mime_type: "image/png"} = asset <- Repo.one(query),
           {:ok, :pass} <- CMS.Import.DocAssets.authorize_ref(asset, %{article_id: id}) do
        image = %{
          digest: asset.content_hash,
          size: asset.size_bytes,
          owner: {field, owner_id},
          asset_id: asset.id,
          object_key: asset.storage_key
        }

        {:cont, {:ok, Map.put(acc, {id, ref.public_ref}, image)}}
      else
        _ -> {:halt, {:error, :export_forbidden}}
      end
    end)
  end

  def originals(snapshot, files, actor) do
    Enum.reduce_while(snapshot.images, {:ok, files}, fn {{id, ref}, image}, {:ok, acc} ->
      version =
        case image.owner do
          {:snapshot_id, _} -> :public
          {:working_copy_id, work_id} -> {:working_copy, work_id}
        end

      with {:ok, site} <- location(snapshot, id, version),
           {:ok, bytes} <- DocImageRead.read(site, actor, id, version, ref),
           true <- bytes.digest == image.digest and bytes.size_bytes == image.size do
        {:cont, {:ok, Map.put(acc, path(image.digest), bytes.bytes)}}
      else
        _ -> {:halt, {:error, :export_unavailable}}
      end
    end)
  end

  def path(digest), do: "assets/#{digest}.png"

  defp location(snapshot, id, version) do
    ids = Enum.map(snapshot.trees, & &1.collection.id)
    stage = if version == :public, do: :public, else: :draft

    query =
      from(n in DocsTreeNode,
        where:
          n.community_id == ^snapshot.site.id and n.collection_id in ^ids and
            n.stage == ^stage and n.type == :page and n.doc_id == ^id,
        order_by: n.collection_id,
        limit: 1,
        select: n.collection_id
      )

    case Repo.one(query) do
      nil -> {:error, :export_forbidden}
      collection_id -> {:ok, %{snapshot.site | docs_collection_id: collection_id}}
    end
  end
end
