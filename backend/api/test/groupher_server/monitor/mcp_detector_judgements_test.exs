defmodule GroupherServer.Test.Monitor.McpDetectorJudgementsTest do
  use GroupherServer.TestMate, async: false
  import Ecto.Query
  alias GroupherServer.Monitor
  alias Monitor.Findings.{McpParameterError, Window}
  alias Monitor.Findings.Model.Finding
  alias Monitor.Mcp.Model.Call

  test "有足够正常样本的历史参数组明确恢复，无调用的另一组保持活跃" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    now = DateTime.utc_now(:second)
    range = {:community, community.id}

    for tool <- ["community_analysis_pages", "community_analysis_visitors"], _ <- 1..6 do
      call(community.id, tool, DateTime.add(now, -5400), true)
    end

    first = %{
      from: DateTime.add(now, -7200),
      until: DateTime.add(now, -3600),
      coverage: fn _, _ -> {:ok, :pass} end,
      ingested_before: now
    }

    assert {:ok, _} = Monitor.finding_scan(range, :mcp_parameter_error, first)

    for _ <- 1..30,
        do: call(community.id, "community_analysis_pages", DateTime.add(now, -1800), false)

    second = %{
      from: DateTime.add(now, -3600),
      until: now,
      coverage: fn _, _ -> {:ok, :pass} end,
      ingested_before: now
    }

    {:ok, window} = Window.new(range, second)

    assert {:ok, %{groups: groups}} =
             McpParameterError.detect(window, %{coverage: fn _, _ -> {:ok, :pass} end})

    assert Enum.find(groups, &(&1.component == "community_analysis_pages")).outcome == :recovered

    assert Enum.find(groups, &(&1.component == "community_analysis_visitors")).outcome ==
             :insufficient

    assert {:ok, _} = Monitor.finding_scan(range, :mcp_parameter_error, second)

    findings =
      Repo.all(
        from(f in Finding,
          where: f.community_id == ^community.id and f.detector == "mcp_parameter_error"
        )
      )

    refute Enum.find(findings, &(&1.component == "community_analysis_pages")).active
    assert Enum.find(findings, &(&1.component == "community_analysis_visitors")).active
  end

  defp call(community, tool, at, failed?) do
    at = DateTime.from_unix!(DateTime.to_unix(at, :microsecond), :microsecond)

    Repo.insert!(%Call{
      call_id: Ecto.UUID.generate(),
      environment: Window.environment(),
      community_id: community,
      tool: tool,
      result: if(failed?, do: "rejected", else: "success"),
      transport: "http",
      failure_stage: if(failed?, do: "parameter"),
      failure_field: if(failed?, do: "arguments"),
      error_code: if(failed?, do: "invalid_input"),
      occurred_at: at,
      inserted_at: at,
      duration_ms: 1
    })
  end
end
