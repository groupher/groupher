defmodule GroupherServer.Seed.MonitorApiPlug do
  @moduledoc "本地受控请求复用真实准入与执行管线，长 ID 由服务端生成。"
  use Plug.Builder
  use Plug.ErrorHandler
  plug(Plug.Parsers, parsers: [:json], json_decoder: Jason)
  plug(GroupherServerWeb.RequestLogger)
  plug(:fixture_request_id)

  plug(GroupherServerWeb.GraphQL.Execute,
    schema: GroupherServer.Seed.MonitorApiSchema,
    pipeline: {GroupherServerWeb.GraphQL.OneOfValidation, :plug_pipeline},
    community_max_complexity: 100,
    max_complexity: 100,
    json_codec: Jason
  )

  defp fixture_request_id(conn, _) do
    id = "monitor-v3-server-" <> Enum.map_join(1..3, "", fn _ -> Ecto.UUID.generate() end)
    Logger.metadata(http_request_id: id)
    conn |> assign(:http_request_id, id) |> put_resp_header("x-request-id", id)
  end
end
