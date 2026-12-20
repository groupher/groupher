defmodule GroupherServer.Monitor.API.Buckets do
  @moduledoc """
  接收用户时区换算后的连续 UTC 边界，避免按服务器日期截断自然日。

      客户端 UTC 边界 -> 有界分桶表达式 -> 与总体相同资格的聚合
  """
  import Ecto.Query

  @doc "验证窗口完全覆盖、无重叠和缺口；最多 96 桶，不猜用户时区。"
  def normalize(nil, _), do: {:ok, []}

  def normalize(buckets, %{after: first, before: last})
      when is_list(buckets) and length(buckets) in 1..96 do
    valid =
      Enum.all?(buckets, fn
        %{
          window_start: %DateTime{utc_offset: 0, std_offset: 0} = start,
          window_end: %DateTime{utc_offset: 0, std_offset: 0} = stop
        } ->
          DateTime.before?(start, stop) and DateTime.diff(stop, start) <= 172_800

        _ ->
          false
      end)

    continuous =
      valid and
        Enum.chunk_every(buckets, 2, 1, :discard)
        |> Enum.all?(fn [a, b] ->
          DateTime.compare(a.window_end, b.window_start) == :eq
        end)

    if valid and continuous and DateTime.compare(hd(buckets).window_start, first) == :eq and
         DateTime.compare(List.last(buckets).window_end, last) == :eq do
      {:ok, Enum.with_index(buckets)}
    else
      {:error, :invalid_api_buckets}
    end
  end

  def normalize(_, _), do: {:error, :invalid_api_buckets}

  @doc "在子查询只计算一次秩，外层聚合不重复生成时间参数。"
  def rank(type, buckets) do
    time = if type == :requests, do: :occurred_at, else: :inserted_at

    buckets
    |> Enum.reverse()
    |> Enum.reduce(dynamic([_], -1), fn {bucket, index}, previous ->
      dynamic(
        [r],
        fragment(
          "CASE WHEN ? >= ? AND ? < ? THEN ? ELSE ? END",
          field(r, ^time),
          ^bucket.window_start,
          field(r, ^time),
          ^bucket.window_end,
          ^index,
          ^previous
        )
      )
    end)
  end
end
