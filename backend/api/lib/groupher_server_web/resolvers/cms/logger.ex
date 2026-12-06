defmodule GroupherServerWeb.Resolvers.CMS.Logger do
  @moduledoc """
  将社区日志字段交给 CMS，并保留字段内已加载的 Passport scope。

      GraphQL -> CMS.logger_read
  """

  alias GroupherServer.CMS

  @doc "读取社区日志列表。"
  def list(_root, args, info), do: read(args, info, :list)
  @doc "读取社区日志日统计。"
  def stats(_root, args, info), do: read(args, info, :stats)
  @doc "读取社区日志详情。"
  def detail(_root, args, info), do: read(args, info, :detail)

  defp read(args, info, action) do
    filter = Map.get(args, :filter, %{})
    filter = Map.merge(filter, Map.take(args, [:event_id, :cursor]))
    scope = get_in(args, [:passport_scopes, :community])
    CMS.logger_read(args.community, info.context.cur_user, action, filter, scope)
  end
end
