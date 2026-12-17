defmodule GroupherServer.Observer.API.Model.Request do
  @moduledoc """
  保存 API transport 完成的一次 HTTP 请求，使用服务端请求标识和执行完成后确认的社区归属。

      已完成的 HTTP 请求 -> API.Persist -> 请求摘要
  """

  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @schema_prefix Helper.Constant.DBPrefix.observer()
  schema "api_requests" do
    field(:environment, :string)
    field(:request_id, :string)
    field(:community_id, :integer)
    field(:credential_id, :integer)
    field(:community_ids, {:array, :integer})
    field(:occurred_at, :utc_datetime)
    field(:duration_ms, :integer)
    field(:status, :integer)
  end
end
