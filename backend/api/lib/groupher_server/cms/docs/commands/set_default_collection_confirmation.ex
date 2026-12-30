defmodule GroupherServer.CMS.Docs.Commands.SetDefaultCollectionConfirmation do
  @moduledoc """
  设置社区默认文档集合后保存原操作的社区和集合身份。

      SetDefaultCollection -> Confirmation -> Receipt
  """
  use GroupherServer.CMS.Command.ConfirmationDefinition,
    operation: :docs_set_default_collection,
    data_keys: ["community_id", "collection_id"],
    field_types: %{"community_id" => :integer, "collection_id" => :string}
end
