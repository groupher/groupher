defmodule Helper.QueryBuilder do
  @moduledoc """
  Composes shared Ecto filtering, sorting, pagination, and time-window query packs.

  Domain read models supply their base query and opt into these bounded clauses;
  this module does not own domain-specific visibility rules.

  Business position:

      Domain or web caller
        -> QueryBuilder
        -> normalized value / infrastructure
  """

  import Ecto.Query, warn: false

  alias Helper.Datetime

  @doc """
  Restricts `inserted_at` to the inclusive UTC window from midnight the given number of days or months ago through the end of today.
  """
  def recent_inserted(queryable, months: count) do
    end_of_today = Datetime.now() |> Datetime.end_of_day()
    x_months_ago = Datetime.today() |> Datetime.shift(months: -count) |> Datetime.to_datetime()

    queryable
    |> where([q], q.inserted_at >= ^x_months_ago)
    |> where([q], q.inserted_at <= ^end_of_today)
  end

  def recent_inserted(queryable, days: count) do
    end_of_today = Datetime.now() |> Datetime.end_of_day()
    x_days_ago = Datetime.today() |> Datetime.shift(days: -count) |> Datetime.to_datetime()

    queryable
    |> where([q], q.inserted_at >= ^x_days_ago)
    |> where([q], q.inserted_at <= ^end_of_today)
  end

  @doc "Applies supported `:sort` orders, `:when` insertion windows, and the `:first` limit; ignores unrecognized filters."
  def filter_pack(queryable, filter) when is_map(filter) do
    # The lower the position, the lower the priority.
    queryable
    |> handle_sort_logic(filter)
    |> handle_timestamp_logic(filter)
    |> handle_general_logic(filter)
  end

  defp handle_sort_logic(queryable, filter) do
    Enum.reduce(filter, queryable, fn
      {:sort, :desc_active}, queryable ->
        queryable |> order_by(desc: :active_at)

      {:sort, :asc_active}, queryable ->
        queryable |> order_by(asc: :active_at)

      {:sort, :desc_inserted}, queryable ->
        # queryable |> order_by(^sort_strategy(:desc_inserted))
        queryable |> order_by(desc: :inserted_at)

      {:sort, :asc_inserted}, queryable ->
        queryable |> order_by(asc: :inserted_at)

      {:sort, :desc_index}, queryable ->
        queryable |> order_by(desc: :index)

      {:sort, :asc_index}, queryable ->
        queryable |> order_by(asc: :index)

      {_, _}, queryable ->
        queryable
    end)
  end

  @doc "用同一 UTC 日期构造自然日、周、月或年的左闭右开区间。"
  def calendar_window(period, date) do
    case period do
      :today -> {:ok, {Datetime.beginning_of_day(date), Datetime.end_of_day(date)}}
      :this_week -> {:ok, {Datetime.beginning_of_week(date), Datetime.end_of_week(date)}}
      :this_month -> {:ok, {Datetime.beginning_of_month(date), Datetime.end_of_month(date)}}
      :this_year -> {:ok, {Datetime.beginning_of_year(date), Datetime.end_of_year(date)}}
      _ -> {:error, :invalid_window}
    end
    |> exclusive_end()
  end

  defp exclusive_end({:ok, {start, last}}) do
    {:ok, {start, DateTime.add(last, 1, :microsecond)}}
  end

  defp exclusive_end({:error, _} = error), do: error

  defp handle_timestamp_logic(queryable, %{when: period}) do
    case calendar_window(period, Datetime.today()) do
      {:ok, {start, stop}} ->
        queryable
        |> where([p], p.inserted_at >= ^start)
        |> where([p], p.inserted_at < ^stop)

      {:error, :invalid_window} ->
        queryable
    end
  end

  defp handle_timestamp_logic(queryable, _), do: queryable

  defp handle_general_logic(queryable, filter) do
    Enum.reduce(filter, queryable, fn
      {:first, first}, queryable ->
        queryable |> limit(^first)

      {_, _}, queryable ->
        queryable
    end)
  end
end
