defmodule GroupherServer.Observer.Mcp.ProductConfirmation do
  @moduledoc """
  MCP Findings 产品关联回执的最小结果引用。

      产品关联事务 -> 关联 UUID -> Command Receipt
  """

  require GroupherServer.CMS

  GroupherServer.CMS.command_confirmation(
    operation: :mcp_product_link,
    data_keys: ["link_id"],
    field_types: %{"link_id" => :string}
  )
end
