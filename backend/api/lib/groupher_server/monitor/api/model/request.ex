defmodule GroupherServer.Monitor.API.Model.Request do
  @moduledoc """
  保存 API 用量预留及响应生成事实，使用服务端请求标识与独立确认的社区目标。
  HTTP 状态描述服务端生成的响应，不承诺客户端已收到。

      已完成的 HTTP 请求 -> API.Persist -> 请求摘要
  """

  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @schema_prefix Helper.Constant.DBPrefix.monitor()
  schema "api_requests" do
    field(:environment, :string)
    field(:request_id, :string)
    field(:community_id, :integer)
    field(:credential_id, :integer)
    field(:community_ids, {:array, :integer})
    field(:occurred_at, :utc_datetime)
    field(:duration_ms, :integer)
    field(:status, :integer)
    field(:completed_at, :utc_datetime)
    field(:execution_status, :string)
    field(:execution_error_count, :integer)
    field(:execution_error_classes, {:array, :string})
    field(:operation_type, :string)
    field(:root_field_count, :integer)
    field(:access_complete, :boolean)
  end
end
