defmodule GroupherServerWeb.Resolvers.CMS.Logs do
  @moduledoc """
  将社区日志字段交给 CMS，并保留字段内已加载的 Passport scope。

      GraphQL -> CMS.logs_read
  """

  alias GroupherServer.CMS
  alias GroupherServerWeb.Middleware.Passport

  @doc "读取社区日志列表。"
  def list(_root, args, info), do: read(args, info, :list)
  @doc "读取社区日志日统计。"
  def stats(_root, args, info), do: read(args, info, :stats)
  @doc "读取社区日志详情。"
  def detail(_root, args, info), do: read(args, info, :detail)

  @doc "读取当前社区的发现列表。"
  def findings(_root, args, info), do: find(args, info, :findings_list)

  @doc "读取当前社区的单项发现。"
  def finding(_root, args, info), do: find(args, info, :finding_detail)

  @doc "读取当前社区发现对应的受控证据。"
  def evidence(_root, args, info), do: find(args, info, :finding_evidence)

  defp read(args, info, action) do
    filter = Map.get(args, :filter) || %{}
    filter = Map.merge(filter, Map.take(args, [:event_id, :cursor]))
    scope = Passport.scope(info, :community)
    CMS.logs_read(args.community, info.context.actor, action, filter, scope)
  end

  defp find(args, info, action) do
    options =
      Map.merge(
        Map.get(args, :filter) || %{},
        Map.take(args, [:finding_id, :cursor, :first, :snapshot_token])
      )
      |> Map.reject(fn {_key, value} -> is_nil(value) end)

    scope = Passport.scope(info, :community)

    case CMS.logs_findings(args.community, info.context.actor, action, options, scope) do
      {:error, reason}
      when reason in [
             :invalid_finding_cursor,
             :invalid_finding_filter,
             :invalid_finding_page_size,
             :invalid_finding_sort,
             :finding_query_snapshot_stale,
             :finding_snapshot_stale
           ] ->
        {:error,
         %{
           message: "Refresh the finding or correct its filters.",
           extensions: %{code: Atom.to_string(reason)}
         }}

      result ->
        result
    end
  end
end
