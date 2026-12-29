defmodule GroupherServer.Messaging.DeliveryMessage do
  @moduledoc """
  MSG5.a 隔离文案。只接受逐依据核验结果，私有正文由固定模板构造。

      current reason evidence -> allowed copy -> frozen email payload
  """

  @reasons [:mention, :interaction, :subscription]
  @reminder "你在 Groupher 有新提醒"

  @doc """
  每个事实只选择一个已核实理由。没有已核实理由时，缺证按待核验处理。
  """
  def reason(evidence) when is_map(evidence) do
    case Enum.find(@reasons, &(evidence[&1] == :eligible)) do
      nil ->
        if Enum.all?(@reasons, &(evidence[&1] == :invalid)) do
          {:error, :invalid}
        else
          {:error, :deferred}
        end

      reason ->
        {:ok, reason}
    end
  end

  def reason(_evidence), do: {:error, :deferred}

  @doc """
  仅序列化允许的字段。键由上游分配，必须是独立生成的 128 位不透明值。
  此处只验证编码形状；入口是隔离夹具，正式接入仍须核验真实授权跳转。
  """
  def build(disclosure, key, reasons)
      when disclosure in [:public, :private] and is_binary(key) and length(reasons) > 0 do
    cond do
      not Regex.match?(~r/\A[0-9a-f]{32}\z/, key) ->
        {:error, :invalid_request_key}

      not Enum.all?(reasons, &(&1 in @reasons)) ->
        {:error, :invalid_reason}

      true ->
        {:ok,
         %{
           request_key: key,
           subject: @reminder,
           body: body(disclosure, reasons),
           reauthorize_path: "/inbox"
         }}
    end
  end

  def build(_disclosure, _key, []), do: {:error, :empty_package}
  def build(_disclosure, _key, _reasons), do: {:error, :invalid_message}

  defp body(:private, _reasons), do: @reminder
  defp body(:public, reasons), do: Enum.map_join(reasons, "\n", &public_copy/1)

  defp public_copy(:mention), do: "有人提及了你"
  defp public_copy(:interaction), do: "你有新的互动"
  defp public_copy(:subscription), do: "你订阅的内容有更新"
end
