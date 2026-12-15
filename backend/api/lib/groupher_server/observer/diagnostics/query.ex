defmodule GroupherServer.Observer.Diagnostics.Query do
  @moduledoc """
  统计与列表共用的诊断事件筛选。调用方先完成社区和用户准入。

      授权读取 -> Query -> PostgreSQL
  """
  import Ecto.Query
  alias GroupherServer.Observer
  alias Observer.Diagnostics.Model.{Event, Input}

  @doc """
  构造单社区查询，用户和 Ticket 在同一输入上联合匹配。

  ## Examples

      scoped(community.id, %{initiator_key: "42", ticket_id: ticket_id})
  """
  def scoped(community_id, filter) do
    base = from(e in Event, where: e.community_id == ^community_id)

    base =
      Enum.reduce([:component, :level, :http_request_id, :job_id], base, fn key, query ->
        case Map.get(filter, key) do
          nil -> query
          value -> where(query, [e], field(e, ^key) == ^value)
        end
      end)

    inputs = from(i in Input, where: i.community_id == ^community_id, select: i.event_id)
    inputs = match_input(inputs, :initiator_key, filter[:initiator_key])
    inputs = match_input(inputs, :ticket_id, filter[:ticket_id])

    operation_inputs = match_input(inputs, :operation_ref, filter[:operation_ref])

    base =
      case filter[:operation_ref] do
        nil ->
          base

        ref ->
          where(base, [e], e.operation_ref == ^ref or e.event_id in subquery(operation_inputs))
      end

    case {filter[:initiator_key], filter[:ticket_id]} do
      {nil, nil} ->
        base

      {key, nil} ->
        where(base, [e], e.initiator_key == ^key or e.event_id in subquery(inputs))

      _ ->
        operations =
          inputs
          |> exclude(:select)
          |> where([i], not is_nil(i.operation_ref))
          |> select([i], i.operation_ref)

        where(
          base,
          [e],
          e.event_id in subquery(inputs) or e.operation_ref in subquery(operations)
        )
    end
  end

  defp match_input(query, _key, nil), do: query
  defp match_input(query, key, value), do: where(query, [i], field(i, ^key) == ^value)
end
