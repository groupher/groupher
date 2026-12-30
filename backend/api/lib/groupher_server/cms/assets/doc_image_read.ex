defmodule GroupherServer.CMS.Assets.DocImageRead do
  @moduledoc """
  按请求位置及版本读取 Docs 私有图片。异步对象读取前后分别复核访问权和引用。

      文章版本与图片引用 -> 授权并定位对象 -> 读取私有图片 -> 复核同一资源后返回
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Assets.DocImages
  alias CMS.DocTree.{DefaultCopy, Commands.QueueAccess}
  alias CMS.DocTree.Publication.{Query, SnapshotScope}

  alias CMS.Model.{
    Article,
    ArticleAssetRef,
    ArticleWorkingCopy,
    Community,
    CommunityAsset,
    DocsTreeNode
  }

  def read(community, actor, article_id, version, ref) do
    with {:ok, article_id} <- Ecto.UUID.cast(article_id),
         true <- is_binary(ref) and Regex.match?(~r/\Aasset_[a-zA-Z0-9_-]{1,74}\z/, ref),
         {:ok, resource} <- authorize(community, actor, article_id, version, ref),
         {:ok, image} <- DocImages.read(resource),
         {:ok, ^resource} <- authorize(community, actor, article_id, version, ref) do
      {:ok, image}
    else
      _ -> {:error, :doc_image_unavailable}
    end
  end

  defp authorize(community, actor, article_id, version, ref) do
    with {:ok, owner} <- owner(community, actor, article_id, version),
         {:ok, resource} <- resource(owner, article_id, ref) do
      {:ok, resource}
    else
      _ -> {:error, :doc_image_unavailable}
    end
  end

  defp owner(community, actor, article_id, :public) do
    with %Ecto.Query{} = visible <-
           CMS.Gate.scope(Article, actor, :read, CMS.Gate.Context.Scope.Doc.public()) do
      query =
        from([a, gate_article_public: public] in visible,
          where: a.id == ^article_id and a.thread == :doc,
          select: public.snapshot_id
        )

      query =
        case community do
          nil ->
            query

          %Community{id: id, docs_collection_id: collection_id} when is_binary(collection_id) ->
            case CMS.Docs.Collections.target(community, collection_id) do
              {:ok, _} ->
                from([a, gate_article_binding: binding] in query,
                  join: n in DocsTreeNode,
                  on: n.doc_id == a.id and n.community_id == binding.community_id,
                  where:
                    binding.community_id == ^id and n.collection_id == ^collection_id and
                      n.stage == :public and n.type == :page
                )

              _ ->
                nil
            end

          _ ->
            nil
        end

      if query do
        case Repo.one(from(q in query, distinct: true)) do
          nil -> {:error, :doc_image_unavailable}
          id -> {:ok, {:snapshot_id, id}}
        end
      else
        {:error, :doc_image_unavailable}
      end
    end
  end

  defp owner(%Community{} = site, actor, article_id, {:working_copy, id})
       when not is_nil(actor) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         {:ok, site} <- CMS.Docs.Collections.target(site, site.docs_collection_id),
         %ArticleWorkingCopy{article_id: ^article_id, scope_type: scope} <-
           Repo.get(ArticleWorkingCopy, id) do
      case scope do
        :default ->
          with true <-
                 Repo.exists?(
                   from(n in DocsTreeNode,
                     where:
                       n.community_id == ^site.id and n.collection_id == ^site.docs_collection_id and
                         n.doc_id == ^article_id and n.stage == :draft and n.type == :page
                   )
                 ),
               {:ok, %{working_copy: %{id: ^id}}} <- DefaultCopy.read(site, article_id, actor) do
            {:ok, {:working_copy_id, id}}
          end

        :workspace ->
          with {:ok, %{working_copy: %{id: ^id}}} <-
                 QueueAccess.read_member(site, article_id, actor) do
            {:ok, {:working_copy_id, id}}
          end
      end
    end
  end

  defp owner(%Community{} = site, actor, article_id, {:snapshot, id}) when not is_nil(actor) do
    with {:ok, id} <- Ecto.UUID.cast(id) do
      Query.snapshot(site, actor, :docs_history_read, fn context ->
        query = SnapshotScope.query(site, actor, context, article_id)

        if Repo.exists?(from(s in query, where: s.id == ^id)) do
          {:ok, {:snapshot_id, id}}
        else
          {:error, :doc_image_unavailable}
        end
      end)
    end
  end

  defp owner(%Community{} = site, actor, article_id, {:version, id}) when not is_nil(actor) do
    with {:ok, id} <- Ecto.UUID.cast(id) do
      case {Repo.get(ArticleWorkingCopy, id), Repo.get(CMS.Model.ArticleSnapshot, id)} do
        {%ArticleWorkingCopy{}, nil} -> owner(site, actor, article_id, {:working_copy, id})
        {nil, %CMS.Model.ArticleSnapshot{}} -> owner(site, actor, article_id, {:snapshot, id})
        _ -> {:error, :doc_image_unavailable}
      end
    end
  end

  defp owner(_, _, _, _), do: {:error, :doc_image_unavailable}

  defp resource({field, owner_id}, article_id, ref) do
    query =
      from(r in ArticleAssetRef,
        join: a in CommunityAsset,
        on: a.id == r.asset_id and a.community_id == r.community_id,
        where:
          field(r, ^field) == ^owner_id and r.usage == :inline and r.block_type == "img" and
            r.source == "plate" and a.public_ref == ^ref and a.requires_reader_access and
            a.storage == "docs-private" and a.status == :active and a.thread == :doc,
        distinct: true,
        select: a
      )

    with %CommunityAsset{} = asset <- Repo.one(query),
         {:ok, :pass} <- CMS.Import.DocAssets.authorize_ref(asset, %{article_id: article_id}) do
      {:ok,
       %{
         object_key: asset.storage_key,
         digest: asset.content_hash,
         mime_type: asset.mime_type,
         size_bytes: asset.size_bytes,
         owner_id: owner_id
       }}
    else
      _ -> {:error, :doc_image_unavailable}
    end
  end
end
