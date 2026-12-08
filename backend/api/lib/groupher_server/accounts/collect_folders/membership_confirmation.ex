defmodule GroupherServer.Accounts.CollectFolders.MembershipConfirmation do
  @moduledoc """
  Confirms collect-folder membership writes for add and remove operations.

  首次响应沿用本次写入的预览刷新标记。重放时客户端应刷新预览，
  因为首次响应可能未送达。该显示提示无需写入回执。

      collect add / remove
        -> MembershipConfirmation
        -> Receipt persistence / recovery
  """

  require GroupherServer.CMS

  GroupherServer.CMS.command_confirmation(
    operation: :collect_add,
    operations: [:collect_add, :collect_remove],
    data_keys: ["article_id", "folder_id", "operation", "total_count"],
    transient_fields: [:preview_requested],
    field_types: %{
      "article_id" => :string,
      "folder_id" => :string,
      "operation" => :string,
      "total_count" => :integer
    }
  )
end
