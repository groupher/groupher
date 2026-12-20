defmodule GroupherServer.Monitor.Access do
  @moduledoc """
  凭据访问审计的领域入口。

      Monitor -> CredentialAccess -> Persist
  """

  @doc "记录服务端确定的准入决策。"
  defdelegate record(attrs), to: __MODULE__.Persist
end
