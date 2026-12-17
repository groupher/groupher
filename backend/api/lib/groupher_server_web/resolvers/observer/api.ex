defmodule GroupherServerWeb.Resolvers.Observer.Api do
  @moduledoc """
  将字段的 API 观察范围和 Passport 事实交给 Observer。

      GraphQL 字段事实 -> Observer API -> 请求或准入决定
  """
  alias GroupherServer.{CMS, Observer}
  alias GroupherServerWeb.Middleware.Passport

  @doc "按当前授权分页读取 API 请求或准入决定。"
  def page(_, args, info) do
    {range, facts} = scope(args, info)

    options =
      Map.merge(
        args.filter,
        Map.filter(Map.take(args, [:first, :cursor]), fn {_, v} -> not is_nil(v) end)
      )

    case Observer.api_events(range, info.context[:actor], facts, options) do
      {:error, :permission_denied} ->
        {:error, CMS.permission_denied_error()}

      {:error, reason} ->
        {:error, %{message: "请检查 API 观察时间或分页条件。", extensions: %{code: Atom.to_string(reason)}}}

      result ->
        result
    end
  end

  defp scope(%{community: %{id: id}}, info) do
    {{:community, id}, Passport.scope(info, :community)}
  end

  defp scope(_, info), do: {:global, Passport.scope(info, :global)}
end
