defmodule GroupherServer.Observer.Periods do
  @moduledoc """
  使用客户端所在时区换算出的 UTC 日界线构造互斥的自然日分组。

      UTC 日界线 -> SQL 分组秩 -> 授权后的计数与稳定分页
  """

  import Ecto.Query

  @names [:today, :yesterday, :past_week, :past_month, :earlier, :unknown]

  @doc "验证边界的顺序和跨度。窗口只影响已有授权的行。"
  def boundaries(nil), do: {:ok, nil}

  def boundaries(%{
        today: today,
        yesterday: yesterday,
        week: week,
        month: month,
        tomorrow: tomorrow
      }) do
    spans = [{tomorrow, today, 1}, {today, yesterday, 1}, {yesterday, week, 5}, {week, month, 23}]

    valid? =
      Enum.all?(spans, fn
        {%DateTime{} = stop, %DateTime{} = start, days} ->
          abs(DateTime.diff(stop, start) - days * 86_400) <= 10_800

        _ ->
          false
      end)

    if valid? do
      {:ok, {tomorrow, today, yesterday, week, month}}
    else
      {:error, :invalid_observer_periods}
    end
  end

  def boundaries(_), do: {:error, :invalid_observer_periods}

  @doc "返回可用于分组和排序的 SQL 表达式，历史未知与更早分开。"
  def rank(field, {_tomorrow, today, yesterday, week, month}) do
    dynamic(
      [row],
      fragment(
        "CASE WHEN ? IS NULL THEN 5 WHEN ? >= ? THEN 0 WHEN ? >= ? THEN 1 WHEN ? >= ? THEN 2 WHEN ? >= ? THEN 3 ELSE 4 END",
        field(row, ^field),
        field(row, ^field),
        ^today,
        field(row, ^field),
        ^yesterday,
        field(row, ^field),
        ^week,
        field(row, ^field),
        ^month
      )
    )
  end

  @doc "生成 GraphQL 组标识。"
  def name(rank) when is_integer(rank), do: Enum.at(@names, rank)

  @doc "按当前筛选后的所有授权结果计数。"
  def counts(query, rank) do
    rows = select(query, ^%{group_rank: rank})

    from(q in subquery(rows), group_by: q.group_rank, select: {q.group_rank, count()})
    |> GroupherServer.Repo.all()
    |> Enum.sort()
    |> Enum.map(fn {key, count} -> %{period: name(key), count: count} end)
  end
end
