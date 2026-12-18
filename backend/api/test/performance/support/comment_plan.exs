defmodule GroupherServer.Performance.CommentPlan do
  @moduledoc false

  import ExUnit.Assertions
  alias GroupherServer.Repo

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
    key = {Repo, :scenario_query_observer}
    result_key = {__MODULE__, make_ref()}

    previous_observer =
      Process.put(key, fn
        :all, %Ecto.Query{from: %{source: {"comments", _}}, limit: limit} = query
        when not is_nil(limit) ->
          if is_nil(query.offset) == (variant == :cursor) do
            Process.put(result_key, [query | Process.get(result_key, [])])
          end

        _, _ ->
          nil
      end)

    {response, queries} =
      try do
        {request.(), Process.get(result_key, [])}
      after
        Process.delete(result_key)

        if previous_observer do
          Process.put(key, previous_observer)
        else
          Process.delete(key)
        end
      end

    assert [query] = queries, "expected one #{variant} comment page SELECT"

    assert {:ok, [%{"Plan" => root}]} =
             Repo.explain(:all, query,
               analyze: true,
               buffers: true,
               timing: false,
               format: :map,
               wrap_in_transaction: false
             )

    assert root["Actual Rows"] > 0
    {response, nodes(root)}
  end

  defp nodes(node) do
    [Map.take(node, @fields) | Enum.flat_map(Map.get(node, "Plans", []), &nodes/1)]
  end
end
