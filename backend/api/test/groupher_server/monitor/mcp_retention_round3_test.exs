defmodule GroupherServer.Test.Monitor.McpRetentionRound3Test do
  use GroupherServer.TestMate, async: false
  import Ecto.Query
  alias GroupherServer.{Monitor, Passport}
  alias Monitor.Findings.{Model.Finding, Window, Cursor}
  alias Monitor.Mcp.Model.Call

  test "完整20成员快照4个过留存仍标记expired，16个可读，资格complete保留" do
    now = DateTime.utc_now(:second)
    retained_boundary = DateTime.add(now, -30, :day)
    window_from = DateTime.add(retained_boundary, -450)
    window_until = DateTime.add(window_from, 900)
    old = DateTime.add(retained_boundary, -300)
    readable = DateTime.add(retained_boundary, 300)
    assert DateTime.diff(window_until, window_from) == 900

    refs =
      for index <- 1..20 do
        at = if index <= 4, do: old, else: readable
        at = DateTime.from_unix!(DateTime.to_unix(at, :microsecond), :microsecond)

        call =
          Repo.insert!(%Call{
            call_id: Ecto.UUID.generate(),
            environment: Window.environment(),
            tool: "community_analysis_pages",
            result: "rejected",
            failure_stage: "parameter",
            failure_field: "arguments",
            error_code: "invalid_input",
            transport: "http",
            mcp_release: "fixture-release",
            duration_ms: 1,
            occurred_at: at,
            inserted_at: at
          })

        call.call_id
      end

    finding =
      Repo.insert!(%Finding{
        environment: Window.environment(),
        scope_key: "global",
        source: "mcp",
        component: "community_analysis_pages",
        detector: "mcp_parameter_error",
        detector_version: 2,
        reason: "arguments:invalid_input",
        title: "参数错误",
        active: true,
        status: "open",
        occurrences: 20,
        metrics: %{"failure_field" => "arguments", "error_code" => "invalid_input"},
        evidence_refs: refs,
        evidence_metadata: %{"evidence_completeness" => "complete"},
        first_seen_at: old,
        last_seen_at: readable,
        computed_at: window_until,
        window_from: window_from,
        window_until: window_until,
        ingested_before: window_until
      })

    assert {:ok, page} = Monitor.finding_evidence(:global, finding.finding_id, %{limit: 50})
    assert length(page.entries) == 16
    assert page.evidence_complete
    assert page.evidence_expired
    {:ok, user} = db_insert(:user)

    Repo.insert!(%Passport.Model.GlobalPassport{
      user_id: user.id,
      permissions: %{"mcp.insights.read" => true}
    })

    actor = %GroupherServer.Auth.Actor{user: user}

    query =
      "query($id:ID!,$token:String!){mcpFindingEvidence(findingId:$id,snapshotToken:$token){evidenceComplete evidenceExpired entries{callId}}}"

    assert {:ok, %{data: %{"mcpFindingEvidence" => result}}} =
             Absinthe.run(query, GroupherServerWeb.Schema,
               variables: %{"id" => finding.finding_id, "token" => Cursor.snapshot_token(finding)},
               context: %{actor: actor, cur_user: user}
             )

    assert result["evidenceExpired"]
    assert result["evidenceComplete"]
    assert length(result["entries"]) == 16

    reviewed =
      finding
      |> Ecto.Changeset.change(
        status: "ignored",
        recurrence_at: readable,
        recurrence_release: "fixture-release",
        recurrence_from: finding.window_from,
        recurrence_until: window_until,
        recurrence_ingested_before: window_until,
        recurrence_snapshot: %{"evidence_refs" => refs, "evidence_completeness" => "complete"}
      )
      |> Repo.update!()

    assert {:ok, recurrence} =
             Monitor.finding_evidence(:global, reviewed.finding_id, %{review: true, limit: 50})

    assert length(recurrence.entries) == 16
    assert recurrence.evidence_expired
    assert recurrence.evidence_complete

    recent =
      readable
      |> DateTime.to_unix(:microsecond)
      |> DateTime.from_unix!(:microsecond)

    Repo.update_all(from(c in Call, where: c.call_id in ^refs),
      set: [occurred_at: recent, inserted_at: recent]
    )

    assert {:ok, all_retained} =
             Monitor.finding_evidence(:global, finding.finding_id, %{limit: 50})

    assert length(all_retained.entries) == 20
    refute all_retained.evidence_expired
    assert all_retained.evidence_complete
  end
end
