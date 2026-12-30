defmodule GroupherServer.CMS.DocTree.Commands.UnbindPageConfirmation do
  @moduledoc """
  记录显式解绑的原实例及双侧目标。重放只返回该次解绑的结果。

      解绑结果 -> 记录双侧目标与原实例 -> 重放时复核授权并返回原结果
  """
  use GroupherServer.CMS.Command.ConfirmationDefinition,
    operation: :doc_unbind_page,
    data_keys: [
      "community_id",
      "collection_id",
      "source_community_id",
      "source_collection_id",
      "article_id",
      "binding_instance_id"
    ],
    field_types: %{
      "community_id" => :integer,
      "collection_id" => :string,
      "source_community_id" => :integer,
      "source_collection_id" => :string,
      "article_id" => :string,
      "binding_instance_id" => :integer
    }
end
