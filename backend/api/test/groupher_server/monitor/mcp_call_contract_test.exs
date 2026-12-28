defmodule GroupherServer.Monitor.McpCallContractTest do
  use ExUnit.Case, async: true

  alias GroupherServer.Monitor
  alias Monitor.Mcp.Model.Call

  @contract Application.app_dir(:groupher_server, "priv/mcp-call-contract.json")
            |> File.read!()
            |> Jason.decode!()

  test "accepts every generated MCP tool, including those without a diagnostic summary" do
    for %{"tool" => tool, "summary" => fields} <- @contract do
      attrs = call(tool)
      assert Call.changeset(attrs).valid?, "expected basic Calls for #{tool}"

      summary =
        Map.new(fields, fn
          {"days", [minimum, _]} -> {"days", minimum}
          {"dimension", dimensions} -> {"dimension", hd(dimensions)}
        end)

      assert Call.changeset(Map.put(attrs, :summary, summary)).valid?,
             "expected configured summary for #{tool}"
    end

    refute Call.changeset(call("send_feedback")).valid?
    refute Call.changeset(call("unregistered_tool")).valid?
  end

  test "rejects unapproved summary fields and values for the registered tool" do
    pages = call("community_analysis_pages")
    assert Call.changeset(Map.put(pages, :summary, %{"received" => "REFERRER"})).valid?
    refute Call.changeset(Map.put(pages, :summary, %{"dimension" => "REFERRER"})).valid?
    refute Call.changeset(Map.put(pages, :summary, %{"query" => "private"})).valid?
    refute Call.changeset(Map.put(pages, :summary, %{"days" => 91})).valid?
    refute Call.changeset(Map.put(call("current_user"), :summary, %{"days" => 7})).valid?
  end

  test "accepts the bounded classification for unknown outcomes after headers" do
    for error <- ~w(upstream_timeout upstream_body_unavailable upstream_invalid_response) do
      attrs =
        Map.merge(call("current_user"), %{
          result: "unknown",
          failure_stage: "execution",
          error_code: error
        })

      assert Call.changeset(attrs).valid?
    end
  end

  test "rejects mismatched experimental entry and operation" do
    attrs =
      call("community_analysis_sources")
      |> Map.merge(%{
        entry_tool: "run_query",
        operation: "McpCommunityCapabilities",
        exposure: "discoverable"
      })

    refute Call.changeset(attrs).valid?
    assert Call.changeset(%{attrs | operation: "McpAnalysisTrendSources"}).valid?
  end

  defp call("find_queries") do
    call(:discovery)
    |> Map.merge(%{
      tool: "find_queries",
      entry_tool: "find_queries",
      operation: "McpCommunityCapabilities"
    })
  end

  defp call(tool) do
    %{
      call_id: Ecto.UUID.generate(),
      tool: tool,
      occurred_at: DateTime.utc_now(),
      duration_ms: 1,
      result: "success",
      transport: "http"
    }
  end
end
