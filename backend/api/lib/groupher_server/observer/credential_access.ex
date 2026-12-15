defmodule GroupherServer.Observer.CredentialAccess do
  @moduledoc """
  凭据访问审计的领域入口。

      Observer -> CredentialAccess -> Store
  """

  @doc "记录服务端确定的准入决策。"
  defdelegate record(attrs), to: __MODULE__.Store
end
