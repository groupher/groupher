defmodule GroupherServer.CMS.Docs.Collections do
  @moduledoc """
  解析已授权社区中的文档集合。调用方负责 Gate，写入在集合锁内复核归属。

  默认指向仅供导航和初始化使用。显式目标不存在、已归档或属于其他社区时均拒绝。

      Community -> Collections -> selected Docs target
  """
  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{Community, DocsCollection, DocsCollectionSetting}

  @doc "将明确指定的有效集合附到已授权社区上，不改变社区身份。"
  def target(%Community{} = community, id) when is_binary(id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} -> resolve(community, from(c in active(community), where: c.id == ^uuid))
      :error -> {:error, :invalid_docs_collection}
    end
  end

  def target(_, _), do: {:error, :invalid_docs_collection}

  def by_slug(%Community{} = community, slug) when is_binary(slug) do
    resolve(community, from(c in active(community), where: c.slug == ^slug))
  end

  def navigation(%Community{} = community, actor \\ nil) do
    with {:ok, canonical} <- CMS.DocTree.Query.public_community(community, actor),
         {:ok, default} <- default(canonical),
         {:ok, collections} <- list(canonical) do
      {:ok, %{default_collection_id: default.docs_collection_id, collections: collections}}
    end
  end

  def list(%Community{} = community) do
    {:ok, Repo.all(from(c in active(community), order_by: [c.slug, c.id]))}
  end

  def default(%Community{} = community) do
    query =
      from(c in active(community),
        join: s in DocsCollectionSetting,
        on: s.community_id == c.community_id and s.default_collection_id == c.id
      )

    resolve(community, query)
  end

  defp active(%Community{id: id}) do
    from(c in DocsCollection, where: c.community_id == ^id and is_nil(c.archived_at))
  end

  defp resolve(community, query) do
    case Repo.one(from(c in query, select: c.id)) do
      nil -> {:error, :invalid_docs_collection}
      id -> {:ok, %{community | docs_collection_id: id}}
    end
  end

  @doc "启用 Docs 时使用。串行化首次创建，重复调用保留当前默认指向。"
  def ensure_default(%Community{} = community) do
    with_settings_lock(community, fn ->
      case Repo.get(DocsCollectionSetting, community.id) do
        nil -> insert(community, %{title: "Docs", slug: "docs"}, true)
        _ -> default(community)
      end
    end)
  end

  @doc "在已授权的社区内创建集合。首次创建同时指定默认集合。"
  def create(%Community{} = community, attrs) when is_map(attrs) do
    with_settings_lock(community, fn ->
      insert(community, attrs, is_nil(Repo.get(DocsCollectionSetting, community.id)))
    end)
  end

  @doc "仅修改默认入口，保留原集合的目录和历史。"
  def set_default(%Community{} = community, id) do
    with_settings_lock(community, fn ->
      with {:ok, selected} <- target(community, id),
           {:ok, _} <- point_to(selected) do
        {:ok, selected}
      end
    end)
  end

  defp with_settings_lock(%Community{id: id}, action) do
    Repo.transact(fn ->
      case Repo.one(from(c in Community, where: c.id == ^id, select: c.id, lock: "FOR UPDATE")) do
        nil -> {:error, :invalid_docs_collection}
        _ -> action.()
      end
    end)
  end

  defp insert(community, attrs, first?) do
    with {:ok, row} <-
           Repo.insert(
             DocsCollection.changeset(%DocsCollection{community_id: community.id}, attrs)
           ),
         selected = %{community | docs_collection_id: row.id},
         {:ok, _} <- if(first?, do: point_to(selected), else: {:ok, :unchanged}) do
      {:ok, selected}
    end
  end

  defp point_to(community) do
    Repo.insert(
      %DocsCollectionSetting{
        community_id: community.id,
        default_collection_id: community.docs_collection_id
      },
      on_conflict: {:replace, [:default_collection_id]},
      conflict_target: [:community_id]
    )
  end
end
