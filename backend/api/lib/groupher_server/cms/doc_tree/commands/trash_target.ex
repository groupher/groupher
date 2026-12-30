defmodule GroupherServer.CMS.DocTree.Commands.TrashTarget do
  @moduledoc """
  根据归档节点复核回收站操作的集合归属。定时清理通过持久化的操作 ID 定位集合。

      TrashAction -> TrashTarget -> restore / purge
  """
  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{DocsTrashedTreeNode, TrashAction}

  @doc "操作必须有归档节点，且全部属于调用方已选定的集合。"
  def check(community, hash_id) do
    with {:ok, hash_id} <- Ecto.UUID.cast(hash_id),
         %TrashAction{} = action <-
           Repo.get_by(TrashAction,
             community_id: community.id,
             root_type: "doc_tree_node",
             hash_id: hash_id
           ),
         {:ok, id} <- collection_id(action),
         true <- id == community.docs_collection_id do
      {:ok, :pass}
    else
      _ -> {:error, :invalid_trash_action}
    end
  end

  @doc "为定时清理解析唯一集合。归档记录已删除时保留幂等结果。"
  def scheduled(community, action_id) do
    case Repo.get_by(TrashAction,
           id: action_id,
           community_id: community.id,
           root_type: "doc_tree_node"
         ) do
      nil ->
        {:ok, :already_removed}

      action ->
        with {:ok, id} <- collection_id(action) do
          CMS.Docs.Collections.target(community, id)
        end
    end
  end

  defp collection_id(action) do
    query =
      from(n in DocsTrashedTreeNode,
        where: n.trash_action_id == ^action.id and n.community_id == ^action.community_id,
        distinct: true,
        select: n.collection_id
      )

    case Repo.all(query) do
      [id] when is_binary(id) -> {:ok, id}
      _ -> {:error, :invalid_trash_action}
    end
  end
end
