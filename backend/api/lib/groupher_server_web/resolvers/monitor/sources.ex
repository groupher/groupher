defmodule GroupherServerWeb.Resolvers.Monitor.Sources do
  @moduledoc """
  将每个来源的摘要与完整分组独立交给 Monitor 授权读取。

      GraphQL 来源字段 -> Passport 范围事实 -> Monitor Summary 或 Groups
  """
  alias GroupherServer.{CMS, Monitor}
  alias GroupherServerWeb.Middleware.Passport

  def summary_logs(_, args, info), do: summary("logs", args, info)
  def summary_mcp(_, args, info), do: summary("mcp", args, info)
  def summary_api(_, args, info), do: summary("api", args, info)
  def groups_logs(_, args, info), do: groups("logs", args, info)
  def groups_mcp(_, args, info), do: groups("mcp", args, info)

  defp summary(source, args, info) do
    {range, facts} = scope(args, info)

    Monitor.source_summary(
      range,
      source,
      info.context[:actor],
      facts,
      Map.take(args, [:from, :until])
    )
    |> present()
  end

  defp groups(source, args, info) do
    {range, facts} = scope(args, info)
    opts = args[:filter] || %{}

    opts =
      case opts[:status] do
        value when value in [:open, :resolved, :ignored] ->
          Map.put(opts, :status, Atom.to_string(value))

        _ ->
          opts
      end

    Monitor.finding_groups(range, source, info.context[:actor], facts, opts) |> present()
  end

  defp scope(%{community: %{id: id}}, info) do
    {{:community, id}, Passport.scope(info, :community)}
  end

  defp scope(_, info), do: {:global, Passport.scope(info, :global)}
  defp present({:error, :permission_denied}), do: {:error, CMS.permission_denied_error()}

  defp present({:error, reason}) do
    {:error, %{message: "请刷新当前来源或检查查询条件。", extensions: %{code: Atom.to_string(reason)}}}
  end

  defp present(result), do: result
end
