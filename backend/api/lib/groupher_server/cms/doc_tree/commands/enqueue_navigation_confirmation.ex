defmodule GroupherServer.CMS.DocTree.Commands.EnqueueNavigationConfirmation do
  @moduledoc """
  记录导航入队后的集合及队列版本。

      导航入队结果 -> 记录社区、集合和队列版本 -> 重放时复核队列写权限
  """

  use GroupherServer.CMS.Command.ConfirmationDefinition,
    operation: :doc_enqueue_navigation,
    data_keys: ["community_id", "collection_id", "queue_revision"],
    field_types: %{
      "community_id" => :integer,
      "collection_id" => :string,
      "queue_revision" => :integer
    }
end
