defmodule GroupherServer.CMS.DocTree.Commands.UnbindPage do
  @moduledoc """
  仅在明确请求时解除已撤下的社区绑定。旧请求与回执均绑定到原实例。

      目标集合与原绑定实例 -> 双侧授权 -> 确认本地位置已撤下 -> 解除绑定并记录回执
  """
  use GroupherServer.CommandPipeline, adapter: GroupherServer.CMS.CommandPipelineAdapter

  alias GroupherServer.{Accounts, CMS}
  alias Accounts.Model.User
  alias CMS.DocTree.Commands.UnbindPageConfirmation, as: Confirmation
  alias CMS.DocTree.{Commands.CollectionTarget, Unbind}
  alias CMS.Model.Community

  @pipeline operation: :doc_unbind_page,
            confirmation: Confirmation,
            target: :community,
            params: [:collection_id, :attrs]
  receipt_pipeline run_receipt(community, collection_id, attrs, actor, command_id) do
    prepare(fn -> CollectionTarget.prepare(community, collection_id) end)

    gate(fn candidate -> Unbind.admit(candidate, attrs, actor) end)

    change(fn {source, target}, operation_ref ->
      Unbind.run(source, target, attrs, actor, operation_ref)
    end)

    confirm(fn source ->
      {:ok,
       %Confirmation{
         data: %{
           "community_id" => community.id,
           "collection_id" => collection_id,
           "source_community_id" => source.id,
           "source_collection_id" => attrs.source_collection_id,
           "article_id" => attrs.article_id,
           "binding_instance_id" => attrs.binding_instance_id
         }
       }}
    end)

    present(fn confirmation ->
      with {:ok, target} <- CollectionTarget.replay(community, confirmation),
           {:ok, :pass} <- Unbind.recheck(target, confirmation.data, actor) do
        {:ok, %{done: true}}
      end
    end)
  end

  @doc "解除选定社区的原绑定，保留其他社区的公开位置及共享正文。"
  def execute(
        %Community{} = community,
        %{
          source_community: slug,
          source_collection_id: collection_id,
          article_id: article_id,
          binding_instance_id: instance_id
        } = attrs,
        %User{} = actor,
        command_id
      )
      when map_size(attrs) == 4 and is_binary(slug) and byte_size(slug) > 0 and
             instance_id in 1..9_223_372_036_854_775_807 and is_binary(command_id) do
    with {:ok, collection_id} <- Ecto.UUID.cast(collection_id),
         {:ok, article_id} <- Ecto.UUID.cast(article_id) do
      attrs = %{attrs | source_collection_id: collection_id, article_id: article_id}
      run_receipt(community, community.docs_collection_id, attrs, actor, command_id)
    else
      :error -> {:error, :invalid_docs_unbind}
    end
  end

  def execute(_, _, _, _), do: {:error, :invalid_docs_unbind}
end
