defmodule GroupherServer.Auth.CredentialErrors do
  @moduledoc """
  凭据管理 -> 错误分类 -> 稳定协议错误
  """

  use GroupherServer.ErrorCat, namespace: {:auth, :credential}

  error(:credential_not_found, code: 4361)
  error(:credential_conflict, code: 4362)
  error(:credential_invalid, code: 4363)
end
