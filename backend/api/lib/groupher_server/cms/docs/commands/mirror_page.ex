defmodule GroupherServer.CMS.Docs.Commands.MirrorPage do
  @moduledoc """
  从有效公开位置建立镜像，保留文章身份，仅将目标目录变更加入发布队列。

      镜像请求 -> 目标集合与命令指纹 -> 双侧授权 -> 镜像工作流 -> 回执
      首次提交或重放 -> 复核授权与来源 -> 原始节点和目录版本
  """
  use GroupherServer.CommandPipeline, adapter: GroupherServer.CMS.CommandPipelineAdapter

  alias GroupherServer.{Accounts, CMS}
  alias Accounts.Model.User
  alias CMS.Docs.Commands.MirrorPageConfirmation, as: Confirmation
  alias CMS.Docs.Mirror
  alias CMS.DocTree.Commands.CollectionTarget
  alias CMS.Model.Community

  @pipeline operation: :doc_mirror_page,
            confirmation: Confirmation,
            target: :community,
            params: [:collection_id, :revision, :attrs]
  receipt_pipeline run_receipt(community, collection_id, revision, attrs, actor, command_id) do
    prepare(fn -> CollectionTarget.prepare(community, collection_id) end)

    gate(fn candidate -> Mirror.admit(candidate, attrs, actor) end)

    change(fn {source, target, context}, operation_ref ->
      Mirror.run(source, target, context, revision, attrs, actor, operation_ref)
    end)

    confirm(fn result ->
      {:ok,
       %Confirmation{
         data: %{
           "community_id" => community.id,
           "collection_id" => collection_id,
           "source_community_id" => result.source_community_id,
           "source_collection_id" => attrs.source_collection_id,
           "node_id" => result.node_id,
           "article_id" => result.article_id,
           "tree_revision" => result.tree_revision
         }
       }}
    end)

    present(fn confirmation -> present_result(confirmation, community, actor) end)
  end

  @doc "在选定集合的父节点下镜像一篇已公开的 Doc。"
  def execute(%Community{} = community, revision, attrs, %User{} = actor, command_id)
      when is_integer(revision) and revision >= 0 and is_binary(command_id) do
    with {:ok, attrs} <- normalize(attrs) do
      run_receipt(community, community.docs_collection_id, revision, attrs, actor, command_id)
    end
  end

  def execute(_, _, _, _, _), do: {:error, :invalid_docs_mirror}

  defp normalize(
         %{
           article_id: article_id,
           source_community: slug,
           source_collection_id: collection_id,
           parent_node_id: parent
         } = attrs
       )
       when map_size(attrs) == 4 and is_binary(slug) and byte_size(slug) > 0 do
    with {:ok, article_id} <- Ecto.UUID.cast(article_id),
         {:ok, collection_id} <- Ecto.UUID.cast(collection_id),
         {:ok, parent} <- Ecto.UUID.cast(parent) do
      {:ok,
       %{
         article_id: article_id,
         source_community: slug,
         source_collection_id: collection_id,
         parent_node_id: parent
       }}
    else
      :error -> {:error, :invalid_docs_mirror}
    end
  end

  defp normalize(_), do: {:error, :invalid_docs_mirror}

  defp present_result(%Confirmation{data: data} = confirmation, community, actor) do
    with {:ok, target} <- CollectionTarget.replay(community, confirmation),
         {:ok, _} <- Mirror.recheck(target, data, actor) do
      {:ok,
       %{
         node_id: data["node_id"],
         article_id: data["article_id"],
         working_copy_id: nil,
         tree_revision: data["tree_revision"]
       }}
    end
  end
end
