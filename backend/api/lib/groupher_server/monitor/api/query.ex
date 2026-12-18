defmodule GroupherServer.Monitor.API.Query do
  @moduledoc """
  API 记录的可信范围、可见性、排序及脱敏展示。

      已授权范围 -> 同源已完成记录 -> 筛选、分页及单条定位
  """
  import Ecto.Query
  alias GroupherServer.{Accounts, Monitor}
  alias Monitor.Access.Model.Event
  alias Monitor.API.Model.Request
  alias Monitor.Findings.Window

  @request_fields ~w(request_id occurred_at completed_at duration_ms status execution_status execution_error_count execution_error_classes operation_type root_field_count access_complete)a
  @decision_fields ~w(request_id stage action result reason)a

  @doc "固定环境与每条记录自身的真实社区；计量预留不可见。"
  def scoped(range, type) do
    query =
      case type do
        :requests -> from(r in Request, where: not is_nil(r.status))
        :decisions -> from(r in Event, where: r.mode == :api)
      end

    query = where(query, [r], r.environment == ^Window.environment())

    case range do
      :global -> query
      {:community, id} -> where(query, [r], r.community_id == ^id)
    end
  end

  @doc "冻结发生时间、留存下界和请求完成可见边界。历史完成行仍保持未知完成时间。"
  def visible(query, type, snapshot) do
    time = time_field(type)

    query =
      where(
        query,
        [r],
        field(r, ^time) >= type(^snapshot.retained_after, :utc_datetime_usec) and
          field(r, ^time) < type(^snapshot.visible_until, :utc_datetime_usec)
      )

    if type == :requests do
      where(
        query,
        [r],
        is_nil(r.completed_at) or
          r.completed_at < type(^snapshot.visible_until, :utc_datetime_usec)
      )
    else
      query
    end
  end

  @doc "同一 UTC 半开窗口用于行和完整计数。"
  def window(query, type, filters) do
    time = time_field(type)
    where(query, [r], field(r, ^time) >= ^filters.after and field(r, ^time) < ^filters.before)
  end

  @doc "用户检索经独立授权后，通过凭据拥有者筛选；不推断请求目标。"
  def user(query, nil), do: query

  def user(query, user_id) do
    credentials = from(c in Accounts.Model.Credential, where: c.user_id == ^user_id, select: c.id)
    where(query, [r], r.credential_id in subquery(credentials))
  end

  @doc "定位记录前仍使用与列表完全相同的范围和可见性。"
  def identity(query, :requests, id) when is_binary(id) and byte_size(id) in 1..128 do
    {:ok, where(query, [r], r.request_id == ^id)}
  end

  def identity(query, :decisions, id)
      when is_integer(id) and id in 1..9_223_372_036_854_775_807 do
    {:ok, where(query, [r], r.id == ^id)}
  end

  def identity(query, :decisions, id) when is_binary(id) and byte_size(id) in 1..19 do
    case Integer.parse(id) do
      {id, ""} -> identity(query, :decisions, id)
      _ -> {:error, :api_record_not_found}
    end
  end

  def identity(_, _, _), do: {:error, :api_record_not_found}

  @doc "按发生时间与稳定 ID 排序；耗时缺失永远排在有样本之后。"
  def ordered(query, type, sort) do
    time = time_field(type)

    case sort do
      :recent ->
        order_by(query, [r], desc: field(r, ^time), desc: r.id)

      :oldest ->
        order_by(query, [r], asc: field(r, ^time), asc: r.id)

      :slowest ->
        order_by(query, [r], desc_nulls_last: r.duration_ms, desc: field(r, ^time), desc: r.id)

      :fastest ->
        order_by(query, [r], asc_nulls_last: r.duration_ms, desc: field(r, ^time), desc: r.id)
    end
  end

  @doc "在相同排序合同下恢复位置，不使用 offset。"
  def after_position(query, _, _, nil), do: query

  def after_position(query, type, sort, {primary, at, id}) do
    time = time_field(type)

    case sort do
      :recent ->
        where(query, [r], field(r, ^time) < ^at or (field(r, ^time) == ^at and r.id < ^id))

      :oldest ->
        where(query, [r], field(r, ^time) > ^at or (field(r, ^time) == ^at and r.id > ^id))

      sort when sort in [:slowest, :fastest] ->
        duration_position(query, time, sort, primary, at, id)
    end
  end

  defp duration_position(query, time, _, nil, at, id) do
    where(
      query,
      [r],
      is_nil(r.duration_ms) and (field(r, ^time) < ^at or (field(r, ^time) == ^at and r.id < ^id))
    )
  end

  defp duration_position(query, time, sort, duration, at, id) do
    direction =
      if sort == :slowest do
        dynamic([r], r.duration_ms < ^duration)
      else
        dynamic([r], r.duration_ms > ^duration)
      end

    position =
      dynamic(
        [r],
        ^direction or is_nil(r.duration_ms) or
          (r.duration_ms == ^duration and
             (field(r, ^time) < ^at or (field(r, ^time) == ^at and r.id < ^id)))
      )

    where(query, ^position)
  end

  @doc "生成仅含公开位置值的内部游标数据。"
  def position(row, type, sort) do
    at = Map.fetch!(row, time_field(type))
    primary = if sort in [:slowest, :fastest], do: row.duration_ms, else: DateTime.to_unix(at)
    [primary, DateTime.to_unix(at, :microsecond), row.id]
  end

  @doc "统一两类展示字段，但保留各自稳定身份与独立语义。"
  def present(%Request{} = row) do
    row
    |> Map.take(@request_fields)
    |> Map.merge(%{record_type: :requests, record_id: row.request_id})
  end

  def present(%Event{} = row) do
    row
    |> Map.take(@decision_fields)
    |> Map.merge(%{
      record_type: :decisions,
      record_id: Integer.to_string(row.id),
      occurred_at: row.inserted_at
    })
  end

  defp time_field(:requests), do: :occurred_at
  defp time_field(:decisions), do: :inserted_at
end
