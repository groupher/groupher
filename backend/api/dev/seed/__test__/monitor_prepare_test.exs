Code.require_file("seed_helper.exs", __DIR__)

for name <- ~w(api_resolver api_schema api_plug prepare) do
  Code.require_file("../monitor/#{name}.ex", __DIR__)
end

defmodule GroupherServer.Seed.MonitorPrepareTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{Monitor, Repo}
  alias GroupherServer.Seed.Monitor.Prepare
  alias GroupherServer.Seed.TestSupport

  for offset <- [0, 300, 600] do
    test "MCP seed survives quarter-hour scheduling and reentry at offset #{offset}" do
      {:ok, user} = db_insert(:user)
      {:ok, community} = mock_community(user)
      binding = TestSupport.register(user, "owner")
      now = DateTime.utc_now(:second)
      boundary = DateTime.from_unix!((div(DateTime.to_unix(now), 900) + 1) * 900)
      first = DateTime.add(boundary, unquote(offset))
      calls = record_calls(community, now, "rejected")
      saved = %{"first_until" => DateTime.to_iso8601(first), "call_ids" => calls}
      key = "monitor_v3:" <> community.slug
      binding |> Ecto.Changeset.change(raw: Map.put(binding.raw, key, saved)) |> Repo.update!()
      input = %{"alias" => "owner", "community" => community.slug}
      assert {:ok, result} = Prepare.run("fixture-test", input)

      assert result["api_confirmation_earliest_until"] ==
               DateTime.to_iso8601(DateTime.add(first, 300))

      scope = {:community, community.id}
      opts = %{source: "mcp", status: "open"}
      assert {:ok, %{total: 1, entries: [finding]}} = Monitor.findings_list(scope, opts)
      expected = if unquote(offset) == 0, do: DateTime.add(first, 300), else: first
      assert finding.window_until == expected
      assert DateTime.diff(finding.window_until, finding.window_from) == 3600
      assert DateTime.compare(finding.created_at, DateTime.utc_now(:second)) != :gt
      assert finding.first_seen_at == now
      assert finding.last_seen_at == now

      assert {:ok, :pending_window} =
               Monitor.mcp_finding_scan(
                 scope,
                 :mcp_parameter_error,
                 boundary,
                 DateTime.add(boundary, 1)
               )

      assert {:ok, %{total: 1}} = Monitor.findings_list(scope, opts)
      assert {:ok, ^result} = Prepare.run("fixture-test", input)

      # 有足量正常调用且覆盖完整时，原参数错误组照常退出活跃列表。
      later = DateTime.add(boundary, 4500)
      record_calls(community, DateTime.add(later, -30), "success")

      assert {:ok, %{result: :applied, findings: 0}} =
               Monitor.finding_scan(scope, :mcp_parameter_error, %{
                 from: DateTime.add(later, -3600),
                 until: later,
                 ingested_before: later,
                 coverage: fn _, _ -> {:ok, :pass} end
               })

      assert {:ok, %{total: 0}} = Monitor.findings_list(scope, opts)
    end
  end

  defp record_calls(community, time, result) do
    for _ <- 1..6 do
      id = Ecto.UUID.generate()

      attrs = %{
        call_id: id,
        request_id: Ecto.UUID.generate(),
        tool: "community_analysis_pages",
        occurred_at: DateTime.truncate(time, :microsecond),
        duration_ms: 12,
        result: result,
        transport: "http",
        community_id: community.id,
        community_slug: community.slug
      }

      attrs =
        if result == "rejected",
          do:
            Map.merge(attrs, %{
              failure_stage: "parameter",
              failure_field: "days",
              error_code: "invalid_input"
            }),
          else: attrs

      assert {:ok, :pass} = Monitor.mcp_call_record(attrs)
      id
    end
  end
end
