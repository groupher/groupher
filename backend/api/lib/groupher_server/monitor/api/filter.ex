defmodule GroupherServer.Monitor.API.Filter do
  @moduledoc """
  规范 API 请求与决定的独立筛选合同，所有筛选参与快照绑定。

      API 输入 -> 有界条件 -> 相同列表、计数和查询快照
  """
  import Ecto.Query

  @common [:record_type, :after, :before, :request_id, :credential_id, :login, :sort]
  @requests [:status, :execution_status, :min_duration_ms, :max_duration_ms, :operation_type]
  @decisions [:stage, :action, :result, :reason]
  @execution ~w(succeeded partial_failed failed not_executed unknown)
  @stages ~w(origin_validation credential_authentication operation_admission field_authorization)

  @doc "拒绝错误来源的条件、无效窗口、无界字符串与错误枚举。"
  def normalize(
        %{record_type: type, after: %DateTime{} = first, before: %DateTime{} = last} = opts
      )
      when type in [:requests, :decisions] do
    allowed = @common ++ if(type == :requests, do: @requests, else: @decisions)

    filters =
      Map.drop(opts, [:first, :limit, :cursor, :snapshot_token])
      |> Map.reject(fn {_, v} -> is_nil(v) end)

    if DateTime.before?(first, last) and DateTime.diff(last, first) <= 30 * 86_400 and
         first.utc_offset == 0 and first.std_offset == 0 and last.utc_offset == 0 and
         last.std_offset == 0 and
         Enum.all?(filters, fn {key, value} -> key in allowed and valid?(key, value) end) and
         duration_bounds?(filters) and
         (type == :requests or filters[:sort] not in [:slowest, :fastest]) do
      {:ok, Map.put_new(filters, :sort, :recent)}
    else
      {:error, :invalid_api_filter}
    end
  end

  def normalize(_), do: {:error, :invalid_api_filter}

  defp valid?(:record_type, type), do: type in [:requests, :decisions]
  defp valid?(key, %DateTime{}) when key in [:after, :before], do: true
  defp valid?(:status, value), do: is_integer(value) and value in 100..599
  defp valid?(:execution_status, value), do: value in @execution
  defp valid?(:stage, value), do: value in @stages
  defp valid?(:result, value), do: value in ["allow", "deny"]
  defp valid?(:sort, value), do: value in [:recent, :oldest, :slowest, :fastest]

  defp valid?(:credential_id, value) do
    is_integer(value) and value in 1..9_223_372_036_854_775_807
  end

  defp valid?(key, value) when key in [:min_duration_ms, :max_duration_ms] do
    is_integer(value) and value in 0..2_147_483_647
  end

  defp valid?(key, value) when key in [:request_id, :operation_type, :action, :reason, :login] do
    is_binary(value) and byte_size(value) in 1..128
  end

  defp valid?(_, _), do: false

  defp duration_bounds?(%{min_duration_ms: min, max_duration_ms: max}), do: min <= max
  defp duration_bounds?(_), do: true

  @doc "应用已规范条件；耗时排序只对请求开放。"
  def restrict(query, filters) do
    Enum.reduce(filters, query, fn
      {key, value}, query
      when key in [
             :status,
             :execution_status,
             :operation_type,
             :stage,
             :action,
             :result,
             :reason,
             :request_id,
             :credential_id
           ] ->
        where(query, [r], field(r, ^key) == ^value)

      {:min_duration_ms, value}, query ->
        where(query, [r], r.duration_ms >= ^value)

      {:max_duration_ms, value}, query ->
        where(query, [r], r.duration_ms <= ^value)

      _, query ->
        query
    end)
  end
end
