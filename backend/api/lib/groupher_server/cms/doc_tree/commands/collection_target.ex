defmodule GroupherServer.CMS.DocTree.Commands.CollectionTarget do
  @moduledoc """
  将命令指纹、Gate 返回的社区和回执绑定到同一个显式集合。

      Receipt command -> CollectionTarget -> Gate / replay
  """
  alias GroupherServer.CMS
  alias CMS.Model.Community

  @doc "在申请回执前核对指纹参数与调用方选定的集合。"
  def prepare(%Community{docs_collection_id: id} = community, id) when is_binary(id) do
    case Ecto.UUID.cast(id) do
      {:ok, ^id} -> {:ok, community}
      _ -> {:error, :invalid_docs_collection}
    end
  end

  def prepare(_, _), do: {:error, :invalid_docs_collection}

  @doc "Gate 重新加载社区后，按原目标复核集合归属及有效状态。"
  def restore(
        %Community{id: id, docs_collection_id: collection_id},
        %Community{id: id} = canonical
      ) do
    CMS.Docs.Collections.target(canonical, collection_id)
  end

  def restore(_, _), do: {:error, :invalid_docs_collection}

  @doc "只在回执与当前社区、集合一致且集合仍有效时恢复结果。"
  def replay(
        %Community{id: id, docs_collection_id: collection_id} = community,
        %{data: %{"community_id" => id, "collection_id" => collection_id}}
      ) do
    case CMS.Docs.Collections.target(community, collection_id) do
      {:ok, target} -> {:ok, target}
      {:error, _} -> {:error, CMS.ErrorCat.command_result_unavailable()}
    end
  end

  def replay(_, _), do: {:error, CMS.ErrorCat.command_result_unavailable()}
end
