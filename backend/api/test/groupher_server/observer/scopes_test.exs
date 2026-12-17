defmodule GroupherServer.Test.Observer.ScopesTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{Auth, CMS, Observer, Passport}
  alias Auth.Actor
  alias Observer.Mcp.Model.Call
  alias Passport.Model.GlobalPassport

  test "平台检测独立统计调用，社区检测与证据仅使用已确认归属" do
    {:ok, owner} = db_insert(:user)
    {:ok, stranger} = db_insert(:user)
    {:ok, platform} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, other} = mock_community(stranger)
    actor = %Actor{user: owner}
    platform_actor = %Actor{user: platform}

    Repo.insert!(%GlobalPassport{
      user_id: platform.id,
      permissions: %{"mcp.insights.read" => true}
    })

    {:ok, facts} = CMS.community_passport_scope(owner, community)
    {:ok, global_facts} = Passport.global_scope(platform)
    now = DateTime.utc_now(:second)

    previous =
      DateTime.from_unix!(DateTime.to_unix(now, :microsecond) - 120_000_000, :microsecond)

    for {community_id, slug, failures} <- [
          {community.id, community.slug, 2},
          {other.id, other.slug, 2},
          {nil, nil, 2}
        ] do
      rows =
        for n <- 1..10 do
          %{
            call_id: Ecto.UUID.generate(),
            community_id: community_id,
            community_slug: slug,
            tool: "community_analysis_pages",
            result: if(n <= failures, do: "rejected", else: "success"),
            failure_stage: if(n <= failures, do: "parameter"),
            error_code: if(n <= failures, do: "invalid_input"),
            transport: "http",
            occurred_at: previous,
            inserted_at: previous,
            duration_ms: 1
          }
        end

      Repo.insert_all(
        Call,
        Enum.map(rows, &Map.put(&1, :environment, Observer.Findings.Window.environment()))
      )
    end

    window = %{until: now, from: DateTime.add(now, -1, :day)}
    assert {:ok, %{findings: 1}} = Observer.finding_scan(:global, :mcp_parameter_error, window)

    assert {:ok, %{findings: 0}} =
             Observer.finding_scan({:community, community.id}, :mcp_parameter_error, window)

    assert {:ok, %{findings: 0}} =
             Observer.finding_scan({:community, other.id}, :mcp_parameter_error, window)

    assert {:ok, %{entries: [finding]}} =
             Observer.visible_findings(:list, :global, "mcp", platform_actor, global_facts, %{})

    assert finding.occurrences == 6
    assert finding.metrics["tool_calls"] == 30

    assert {:error, :permission_denied} =
             Observer.visible_findings(:list, :global, "mcp", actor, facts, %{})

    assert {:error, :permission_denied} =
             Observer.visible_findings(
               :list,
               {:community, community.id},
               "mcp",
               platform_actor,
               global_facts,
               %{}
             )

    assert {:error, :finding_not_found} =
             Observer.visible_findings(
               :detail,
               {:community, community.id},
               "mcp",
               actor,
               facts,
               %{finding_id: finding.finding_id}
             )

    evidence = %{finding_id: finding.finding_id, snapshot_token: finding.snapshot_token}

    assert {:ok, %{entries: [_ | _]}} =
             Observer.visible_findings(
               :evidence,
               :global,
               "mcp",
               platform_actor,
               global_facts,
               evidence
             )

    assert {:error, :finding_not_found} =
             Observer.visible_findings(
               :evidence,
               {:community, community.id},
               "mcp",
               actor,
               facts,
               evidence
             )

    assert {:ok, %{entries: entries}} =
             Observer.mcp_view(:page, actor, {:community, community.id}, facts, %{}, %{})

    assert length(entries) == 10
    assert Enum.all?(entries, &(&1.community_id == community.id))
  end
end
