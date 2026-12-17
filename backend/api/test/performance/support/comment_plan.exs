defmodule GroupherServer.Performance.CommentPlan do
  @moduledoc false

  import ExUnit.Assertions
  alias Ecto.Adapters.SQL
  alias GroupherServer.Repo

  @event [:groupher_server, :repo, :query]
  @fields [
    "Node Type",
    "Relation Name",
    "Index Name",
    "Actual Rows",
    "Actual Loops",
    "Rows Removed by Filter",
    "Rows Removed by Index Recheck",
    "Shared Hit Blocks",
    "Shared Read Blocks",
    "Local Hit Blocks",
    "Local Read Blocks",
    "Temp Read Blocks",
    "Temp Written Blocks"
  ]

  def capture(variant, request) when variant in [:offset, :cursor] do
    key = {__MODULE__, make_ref()}
    owner = self()
    Process.put(key, [])

    :ok = :telemetry.attach(key, @event, &__MODULE__.record/4, {owner, key, variant})

    {response, queries} =
      try do
        {request.(), Process.get(key)}
      after
        :telemetry.detach(key)
        Process.delete(key)
      end

    assert [{statement, params}] = queries, "expected one #{variant} comment page SELECT"

    assert %{rows: [[[%{"Plan" => root}]]]} =
             SQL.query!(
               Repo,
               "EXPLAIN (ANALYZE, BUFFERS, TIMING OFF, FORMAT JSON) " <> statement,
               params
             )

    assert root["Actual Rows"] > 0
    {response, nodes(root)}
  end

  def record(
        _event,
        _time,
        %{source: "comments", query: sql, params: params},
        {owner, key, variant}
      )
      when self() == owner and is_list(params) do
    has_offset = String.contains?(sql, " OFFSET ")

    if String.starts_with?(sql, "SELECT ") and String.contains?(sql, " LIMIT ") and
         has_offset == (variant == :offset) do
      Process.put(key, [{sql, params} | Process.get(key)])
    end
  end

  def record(_event, _time, _metadata, _config), do: nil

  defp nodes(node) do
    [Map.take(node, @fields) | Enum.flat_map(Map.get(node, "Plans", []), &nodes/1)]
  end
end
