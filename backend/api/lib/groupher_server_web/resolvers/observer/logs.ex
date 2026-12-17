defmodule GroupherServerWeb.Resolvers.Observer.Logs do
  @moduledoc """
  将平台日志权限和字段私有 Passport 事实交给 Observer。

      平台 Passport 事实 -> Observer Logs -> 事件及证据
  """

  alias GroupherServer.{CMS, Observer}
  alias GroupherServerWeb.Middleware.Passport

  @doc "分页读取平台业务事件。"
  def list(_, args, info), do: read(:list, args, info)

  @doc "读取平台事件统计。"
  def stats(_, args, info), do: read(:stats, args, info)

  @doc "按事件 ID 读取平台业务证据。"
  def detail(_, args, info), do: read(:detail, args, info)

  @doc "读取平台 Logs 来源的发现。"
  def findings(_, args, info), do: visible(:list, args, info)

  @doc "读取平台 Logs 来源的单项发现。"
  def finding(_, args, info), do: visible(:detail, args, info)

  @doc "读取平台 Logs 发现对应的受控证据。"
  def evidence(_, args, info), do: visible(:evidence, args, info)

  defp read(action, args, info) do
    options = Map.merge(args[:filter] || %{}, Map.take(args, [:event_id, :cursor]))

    Observer.platform_logs(info.context[:actor], Passport.scope(info, :global), action, options)
    |> present()
  end

  defp visible(action, args, info) do
    options =
      Map.merge(args[:filter] || %{}, Map.drop(args, [:filter]))
      |> Map.put(:receipt_outcomes, &CMS.command_receipt_outcomes/2)

    Observer.visible_findings(
      action,
      :global,
      "logs",
      info.context[:actor],
      Passport.scope(info, :global),
      options
    )
    |> present()
  end

  defp present({:error, :permission_denied}), do: {:error, CMS.permission_denied_error()}
  defp present({:error, :finding_not_found}), do: {:ok, nil}

  defp present({:error, reason}) when is_atom(reason) do
    {:error, %{message: "请刷新或检查筛选条件。", extensions: %{code: Atom.to_string(reason)}}}
  end

  defp present(result), do: result
end
