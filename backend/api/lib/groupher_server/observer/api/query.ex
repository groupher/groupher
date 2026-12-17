defmodule GroupherServer.Observer.API.Query do
  @moduledoc """
  构造 API 请求和准入决定的独立读取范围与分页结果。

      授权范围 -> 可信归属与时间限制 -> 独立计数和分页
  """

  import Ecto.Query

  alias GroupherServer.{Observer, Repo}
  alias Observer.Access.Model.Event
  alias Observer.API.Model.Request
  alias Observer.Findings.{Cursor, Snapshot, Window}
  alias Observer.Gate

  @retention_days 30

  @doc "对请求或决定单独分页、计数，社区范围只读取已确认归属的行。"
  def page(range, actor, facts, %{record_type: record_type} = opts)
      when record_type in [:requests, :decisions] do
    with {:ok, :pass} <- Gate.read_access(actor, range, "api", facts),
         {:ok, limit} <- Snapshot.page_limit(opts),
         {:ok, bounds} <- bounds(opts),
         {:ok, :pass} <- request_filter(opts[:request_id]),
         binding = {Window.environment(), range, :api, record_type, bounds, opts[:request_id]},
         {:ok, position} <- Cursor.decode(binding, opts[:cursor]) do
      {query, time} = scoped(range, record_type)
      query = restrict(query, time, bounds, opts[:request_id])

      count = Repo.aggregate(query, :count)

      rows =
        query
        |> after_position(time, position)
        |> order_by([row], desc: field(row, ^time), desc: row.id)
        |> limit(^(limit + 1))
        |> Repo.all()

      {entries, rest} = Enum.split(rows, limit)
      last = List.last(entries)

      with {:ok, cursor} <- Cursor.encode(binding, last && {0, Map.fetch!(last, time), last.id}) do
        {:ok,
         %{
           entries: Enum.map(entries, &present(&1, time)),
           total: count,
           end_cursor: cursor,
           has_next_page: rest != []
         }}
      end
    end
  end

  defp scoped(range, :decisions) do
    query = from(e in Event, where: e.mode == :api)

    query =
      case range do
        :global -> query
        {:community, id} -> where(query, [e], e.community_id == ^id)
      end

    {query, :inserted_at}
  end

  defp scoped(:global, :requests) do
    {from(r in Request, where: not is_nil(r.status)), :occurred_at}
  end

  defp scoped({:community, id}, :requests) do
    {from(r in Request, where: r.community_id == ^id and not is_nil(r.status)), :occurred_at}
  end

  defp bounds(%{after: %DateTime{} = start, before: %DateTime{} = stop}) do
    if DateTime.before?(start, stop) and DateTime.diff(stop, start) <= @retention_days * 86_400 do
      {:ok, {start, stop}}
    else
      {:error, :invalid_api_window}
    end
  end

  defp bounds(_), do: {:error, :invalid_api_window}

  defp request_filter(nil), do: {:ok, :pass}
  defp request_filter(id) when is_binary(id) and byte_size(id) <= 128, do: {:ok, :pass}
  defp request_filter(_), do: {:error, :invalid_api_request_id}

  defp restrict(query, time, {start, stop}, request_id) do
    cutoff = DateTime.add(DateTime.utc_now(:second), -@retention_days, :day)

    filter =
      where(
        query,
        [row],
        row.environment == ^Window.environment() and field(row, ^time) >= ^start and
          field(row, ^time) >= ^cutoff and field(row, ^time) < ^stop
      )

    if request_id, do: where(filter, [r], r.request_id == ^request_id), else: filter
  end

  defp after_position(query, _, nil), do: query

  defp after_position(query, time, {_, at, id}) do
    where(query, [row], field(row, ^time) < ^at or (field(row, ^time) == ^at and row.id < ^id))
  end

  defp present(row, :occurred_at) do
    Map.take(row, [:request_id, :occurred_at, :duration_ms, :status])
  end

  defp present(row, :inserted_at) do
    row
    |> Map.take([:request_id, :action, :result, :reason])
    |> Map.put(:occurred_at, row.inserted_at)
  end
end
