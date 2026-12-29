defmodule GroupherServerWeb.Resolvers.Monitor.Presentation do
  @moduledoc """
  统一 Logs、MCP、API 的人工处置状态，不从活跃性或检测判断推断状态。

      Finding.status -> 共享 GraphQL FindingStatus
  """

  def finding_status(%{status: "open"}, _, _), do: {:ok, :open}
  def finding_status(%{status: "resolved"}, _, _), do: {:ok, :resolved}
  def finding_status(%{status: "ignored"}, _, _), do: {:ok, :ignored}

  def finding_status(_, _, _) do
    {:error, %{message: "问题处置状态暂不可用。", extensions: %{code: "finding_status_unavailable"}}}
  end

  @doc "只序列化预先计算的受控健康原因。"
  def health_reason(%{reason: nil}, _, _), do: {:ok, nil}

  def health_reason(%{reason: reason}, _, _) when is_atom(reason) do
    {:ok, Atom.to_string(reason)}
  end

  def health_reason(%{reason: reason}, _, _) when is_binary(reason), do: {:ok, reason}
end
