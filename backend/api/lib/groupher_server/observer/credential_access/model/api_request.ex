defmodule GroupherServer.Observer.CredentialAccess.Model.ApiRequest do
  @moduledoc """
  一次通过社区 API Token 认证的 HTTP 请求，记录认证时生效的社区授权。

      社区 Token 认证 -> Observer -> community_api_requests
  """

  use Ecto.Schema

  @schema_prefix Helper.Constant.DBPrefix.observer()
  schema "community_api_requests" do
    field(:credential_id, :integer)
    field(:community_ids, {:array, :integer})
    field(:request_id, :string)
    field(:inserted_at, :utc_datetime)
  end
end
