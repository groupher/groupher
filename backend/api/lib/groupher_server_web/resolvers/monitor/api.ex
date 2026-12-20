defmodule GroupherServerWeb.Resolvers.Monitor.Api do
  @moduledoc """
  将字段的 API 观察范围和 Passport 事实交给 Monitor。

      GraphQL 字段事实 -> Monitor API -> 请求或准入决定
  """
  alias GroupherServer.{CMS, Monitor}
  alias GroupherServerWeb.Middleware.Passport

  @doc "按当前授权分页读取 API 请求或准入决定。"
  def page(_, args, info) do
    {range, facts} = scope(args, info)

    options =
      Map.merge(
        normalize_filter(args.filter),
        Map.filter(Map.take(args, [:first, :cursor, :snapshot_token]), fn {_, v} ->
          not is_nil(v)
        end)
      )

    case Monitor.page_api_observations(range, info.context[:actor], facts, options) do
      {:error, :permission_denied} ->
        {:error, CMS.permission_denied_error()}

      {:error, reason} ->
        {:error, %{message: "请检查 API 观察时间或分页条件。", extensions: %{code: Atom.to_string(reason)}}}

      result ->
        result
    end
  end

  @doc "在当前字段授权范围直接定位请求或决定，并独立读取关联。"
  def detail(_, args, info) do
    {range, facts} = scope(args, info)

    result =
      Monitor.api_observation(
        range,
        info.context[:actor],
        facts,
        Map.take(args, [:record_type, :record_id])
      )

    case result do
      {:error, :permission_denied} ->
        {:error, CMS.permission_denied_error()}

      {:error, reason} ->
        {:error, %{message: "记录不存在、已过期或当前范围不可见。", extensions: %{code: Atom.to_string(reason)}}}

      result ->
        result
    end
  end

  @doc "按与列表相同的来源和范围读取运行指标，保留未知资格。"
  def stats(_, args, info) do
    {range, facts} = scope(args, info)

    opts =
      Map.merge(normalize_filter(args.filter), Map.take(args, [:buckets, :slow_threshold_ms]))

    case Monitor.api_stats(range, info.context[:actor], facts, opts) do
      {:error, :permission_denied} ->
        {:error, CMS.permission_denied_error()}

      {:error, reason} ->
        {:error, %{message: "统计暂不可用，请检查时间条件或重试。", extensions: %{code: Atom.to_string(reason)}}}

      result ->
        result
    end
  end

  @doc "分页读取当前来源的发现。"
  def findings(_, args, info), do: findings_read(:list, args, info)
  @doc "读取当前来源的发现详情。"
  def finding(_, args, info), do: findings_read(:detail, args, info)
  @doc "读取原检测快照对应的 API 证据。"
  def evidence(_, args, info), do: findings_read(:evidence, args, info)
  @doc "独立读取当前筛选的全量问题分组。"
  def groups(_, args, info), do: findings_read(:groups, args, info)

  defp findings_read(action, args, info) do
    {range, facts} = scope(args, info)

    opts =
      Map.merge(
        args[:filter] || %{},
        Map.take(args, [:finding_id, :cursor, :first, :snapshot_token])
      )

    opts =
      case opts[:status] do
        value when value in [:open, :resolved, :ignored] ->
          Map.put(opts, :status, Atom.to_string(value))

        _ ->
          opts
      end

    result =
      if action == :groups do
        Monitor.finding_groups(range, "api", info.context[:actor], facts, opts)
      else
        Monitor.visible_findings(action, range, "api", info.context[:actor], facts, opts)
      end

    case result do
      {:error, :permission_denied} ->
        {:error, CMS.permission_denied_error()}

      {:error, reason} ->
        {:error, %{message: "请刷新问题或检查筛选条件。", extensions: %{code: Atom.to_string(reason)}}}

      value ->
        value
    end
  end

  defp normalize_filter(%{credential_id: id} = filter)
       when is_binary(id) and byte_size(id) in 1..19 do
    case Integer.parse(id) do
      {id, ""} when id > 0 -> %{filter | credential_id: id}
      _ -> %{filter | credential_id: :invalid}
    end
  end

  defp normalize_filter(filter), do: filter

  defp scope(%{community: %{id: id}}, info) do
    {{:community, id}, Passport.scope(info, :community)}
  end

  defp scope(_, info), do: {:global, Passport.scope(info, :global)}
end
