defmodule GroupherServer.Test.MonitorApiPlug do
  @moduledoc false
  use Plug.Builder
  use Plug.ErrorHandler
  plug(Plug.Parsers, parsers: [:json], json_decoder: Jason)
  plug(GroupherServerWeb.RequestLogger)

  plug(GroupherServerWeb.GraphQL.Execute,
    schema: GroupherServer.Test.MonitorApiSchema,
    pipeline: {GroupherServerWeb.GraphQL.OneOfValidation, :plug_pipeline},
    community_max_complexity: 100,
    max_complexity: 100,
    json_codec: Jason
  )
end
