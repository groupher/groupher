defmodule GroupherServer.CMS.Docs.Commands.CreateCollectionConfirmation do
  @moduledoc """
  创建社区文档集合后保存原操作的社区和集合身份。

      CreateCollection -> Confirmation -> Receipt
  """
  use GroupherServer.CMS.Command.ConfirmationDefinition,
    operation: :docs_create_collection,
    data_keys: ["community_id", "collection_id"],
    field_types: %{"community_id" => :integer, "collection_id" => :string}
end
