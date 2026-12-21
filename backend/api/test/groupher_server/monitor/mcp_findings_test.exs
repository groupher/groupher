defmodule GroupherServer.Test.Monitor.McpFindingsTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{Monitor, Passport, Repo}
  alias Monitor.Findings
  alias Monitor.Findings.Model.{Disposition, Finding}
  alias Monitor.Mcp.Model.Call
  alias Passport.Model.GlobalPassport
  alias GroupherServerWeb.Schema

  @tool "community_analysis_pages"

  test "100 calls produce a single 15% parameter finding and stable evidence across same-second pages" do
    now = DateTime.utc_now(:second)
    current = DateTime.add(now, -60, :second)
    append(current, now, "success", nil, 80)
    append(current, now, "rejected", "parameter", 15)
    append(current, now, "rejected", "authorization", 5)

    assert {:ok, %{result: :applied, findings: 1}} =
             query_profile(:parameters, 1, fn ->
               Monitor.finding_scan(:global, :mcp_parameter_error, window(now, 1))
             end)

    assert {:ok, %{result: :applied, findings: 0}} =
             query_profile(:authorization, 2, fn ->
               Monitor.finding_scan(:global, :mcp_authorization_rate, window(now, 1))
             end)

    assert {:ok, %{entries: [finding]}} = Findings.list(:global, %{source: "mcp"})
    assert finding.component == @tool
    assert finding.occurrences == 15
    assert finding.ratio_ppm == 150_000
    assert finding.metrics["tool_calls"] == 100
    assert finding.metrics["unknown_users"] == 15

    assert {:ok, %{entries: first, has_next_page: true, end_cursor: cursor}} =
             query_profile(:evidence, 1, fn ->
               Monitor.finding_evidence(:global, finding.finding_id, %{limit: 7})
             end)

    # Late arrivals remain excluded from evidence tied to the completed detection window.
    append(current, DateTime.add(now, 2, :second), "rejected", "parameter", 1)

    assert {:ok, %{entries: remaining, has_next_page: false}} =
             Monitor.finding_evidence(:global, finding.finding_id, %{limit: 8, cursor: cursor})

    entries = first ++ remaining
    assert length(entries) == 15
    assert length(Enum.uniq_by(entries, & &1.call_id)) == 15

    assert Enum.all?(
             entries,
             &(&1.error_code == "invalid_enum" and is_nil(&1.login) and is_nil(&1.community_slug))
           )

    assert {:ok, %{result: :stale, findings: 0}} =
             Monitor.finding_scan(:global, :mcp_parameter_error, window(now, 1))

    next_date = DateTime.add(now, 2, :day)

    assert {:ok, %{result: :applied, findings: 0}} =
             Monitor.finding_scan(:global, :mcp_parameter_error, window(next_date, 1))

    assert {:ok, %{entries: [%{active: true}]}} = Findings.list(:global, %{source: "mcp"})

    assert {:ok, %{active: true, evaluation_status: "insufficient"}} =
             Monitor.finding_detail(:global, finding.finding_id)
  end

  test "authorization anomalies require a comparable baseline and retain only authorization evidence" do
    now = DateTime.utc_now(:second)
    current = DateTime.add(now, -60, :second)
    previous = DateTime.add(current, -1, :day)
    append(current, now, "success", nil, 25, "r-auth")
    append(current, now, "rejected", "authorization", 5, "r-auth")
    append(current, now, "rejected", "parameter", 30)

    assert {:ok, %{findings: 0}} =
             Monitor.finding_scan(:global, :mcp_authorization_rate, window(now, 1))

    append(previous, now, "success", nil, 29)
    append(previous, now, "rejected", "authorization", 1)

    assert {:ok, %{findings: 1}} =
             Monitor.finding_scan(
               :global,
               :mcp_authorization_rate,
               window(DateTime.add(now, 3, :second), 1)
             )

    assert {:ok, %{entries: [finding]}} = Findings.list(:global, %{source: "mcp"})
    assert finding.ratio_ppm == 166_666
    assert finding.metrics["baseline_ratio_ppm"] == 33_333
    assert finding.metrics["tool_calls"] == 30
    assert finding.metrics["baseline_calls"] == 30

    assert {:ok, %{entries: entries}} = Monitor.finding_evidence(:global, finding.finding_id)
    assert length(entries) == 5

    assert Enum.all?(
             entries,
             &(&1.error_code == "permission_denied" and &1.failure_stage == "authorization")
           )

    assert {:ok,
            %{
              before: %{sample_size: 30, occurrences: 5, threshold_met: true},
              after: %{sample_size: 0, threshold_met: nil, evidence_status: "insufficient"}
            }} =
             query_profile(:authorization_release_comparison, 2, fn ->
               Findings.compare_releases(
                 :global,
                 finding.finding_id,
                 "r-auth",
                 "r-next",
                 window(now, 1)
               )
             end)

    assert {:ok,
            %{before: %{sample_size: 30, threshold_met: nil, evidence_status: "insufficient"}}} =
             Findings.compare_releases(
               :global,
               finding.finding_id,
               "r-auth",
               "r-next",
               window(now, 20)
             )
  end

  test "authorization recurrences use each closed tool's historical baseline" do
    manager = manager()

    now = DateTime.utc_now(:second)
    current = DateTime.add(now, -60, :second)
    previous = DateTime.add(current, -1, :day)
    tools = [@tool, "community_analysis_overview"]

    for tool <- tools do
      append(previous, now, "success", nil, 30, "r-baseline", nil, tool)
      append(current, now, "success", nil, 25, "r-old", nil, tool)
      append(current, now, "rejected", "authorization", 5, "r-old", nil, tool)
    end

    assert {:ok, %{findings: 2}} = Findings.scan(:global, :mcp_authorization_rate, window(now, 1))

    for finding <- Repo.all(Finding) do
      assert {:ok, %{status: "resolved"}} =
               Findings.decide(:global, finding.finding_id, manager, :resolve, %{
                 release: "r-fixed",
                 expected_version: 0
               })
    end

    recent = DateTime.add(now, 5, :second)
    cutoff = DateTime.add(now, 20, :second)

    for tool <- tools do
      append(recent, cutoff, "success", nil, 25, "r-new", nil, tool)
      append(recent, cutoff, "rejected", "authorization", 5, "r-new", nil, tool)
    end

    assert {:ok, %{findings: 2}} =
             query_profile(:authorization_recurrence, 5, fn ->
               Findings.scan(:global, :mcp_authorization_rate, window(cutoff, 1))
             end)

    for finding <- Repo.all(Finding) do
      assert finding.recurrence_release == "r-new"
      assert finding.recurrence_snapshot["metrics"]["baseline_calls"] == 30

      assert {:ok, %{entries: entries}} =
               Findings.evidence(:global, finding.finding_id, %{review: true})

      assert Enum.frequencies_by(entries, & &1.mcp_release) == %{"r-new" => 5}
    end
  end

  test "同窗修订撤回本次新发布复发快照，并保持人工处置历史" do
    actor = manager()
    now = DateTime.utc_now(:second)
    append(DateTime.add(now, -60), now, "rejected", "parameter", 5, "revision-old")
    assert {:ok, _} = Findings.scan(:global, :mcp_parameter_error, window(now, 1))
    finding = Repo.get_by!(Finding, detector: "mcp_parameter_error")

    assert {:ok, decided} =
             Findings.decide(:global, finding.finding_id, actor, :resolve, %{
               release: "revision-fixed",
               expected_version: 0
             })

    target = DateTime.add(decided.disposition_at, 20)
    occurred = DateTime.add(decided.disposition_at, 5)
    append(occurred, target, "rejected", "parameter", 5, "revision-new")
    assert {:ok, _} = Findings.scan(:global, :mcp_parameter_error, window(target, 1))
    assert Repo.get!(Finding, finding.finding_id).recurrence_release == "revision-new"
    append(occurred, DateTime.add(target, 1), "success", nil, 300, "revision-new")
    revised = Map.put(window(target, 1), :ingested_before, DateTime.add(target, 1))
    assert {:ok, _} = Findings.scan(:global, :mcp_parameter_error, revised)
    restored = Repo.get!(Finding, finding.finding_id)
    assert restored.recurrence_snapshot == nil
    refute restored.active
    assert restored.status == "resolved"
    assert restored.status_version == 1
    assert restored.evidence_refs == finding.evidence_refs
  end

  test "closed findings retain historical evidence and reopen only after review of a new release" do
    manager = manager()
    manager_id = manager.user.id
    other_manager = manager()
    other_manager_id = other_manager.user.id

    now = DateTime.utc_now(:second)
    old = DateTime.add(now, -60, :second)
    append(old, now, "rejected", "parameter", 5, "r-old")
    append(old, now, "success", nil, 30, "r-before-fix")

    assert {:ok, %{findings: 1}} =
             Findings.scan(:global, :mcp_parameter_error, window(now, 1))

    assert {:ok, %{entries: [%{finding_id: id, status: "open", status_version: 0}]}} =
             Findings.list(:global, %{source: "mcp"})

    assert {:ok, %{status: "resolved", status_version: 1, disposition_release: "r-fixed"}} =
             Findings.decide(:global, id, manager, :resolve, %{
               release: "r-fixed",
               expected_version: 0
             })

    assert {:error, :finding_disposition_conflict} =
             Findings.decide(:global, id, other_manager, :ignore, %{
               release: "r-fixed",
               expected_version: 0
             })

    assert {:error, :finding_recurrence_unverified} =
             Findings.decide(:global, id, manager, :reopen, %{
               release: "r-fixed",
               expected_version: 1
             })

    assert {:ok, %{entries: []}} = Findings.list(:global, %{source: "mcp"})

    assert {:ok, [%{finding_id: ^id, status: "resolved", disposition_at: resolved_at}]} =
             Findings.details(:global, [id, Ecto.UUID.generate(), id])

    cutoff = DateTime.add(resolved_at, 20, :second)
    post_fix = DateTime.add(resolved_at, 5, :second)
    late = DateTime.add(resolved_at, -1, :second)
    append(post_fix, cutoff, "rejected", "parameter", 5, "r-fixed")
    append(post_fix, cutoff, "rejected", "parameter", 5, "r-before-fix")
    append(post_fix, cutoff, "rejected", "parameter", 5)
    append(late, cutoff, "rejected", "parameter", 5, "r-late")

    assert {:ok, %{findings: 1}} =
             Findings.scan(:global, :mcp_parameter_error, window(cutoff, 1))

    assert {:ok, %{entries: []}} = Findings.list(:global, %{source: "mcp"})

    assert {:ok, %{entries: [%{status: "resolved", recurrence_release: nil, occurrences: 5}]}} =
             Findings.list(:global, %{source: "mcp", status: "resolved"})

    next_cutoff = DateTime.add(cutoff, 20, :second)
    append(post_fix, next_cutoff, "success", nil, 500, "r-fixed")
    append(post_fix, next_cutoff, "rejected", "parameter", 5, "r-new")

    # The new release reaches the threshold by itself, even when its traffic is diluted overall.
    assert {:ok, %{findings: 0}} =
             query_profile(:recurrence, 3, fn ->
               Findings.scan(:global, :mcp_parameter_error, window(next_cutoff, 1))
             end)

    assert {:ok, %{entries: [%{status: "resolved", recurrence_release: "r-new"}]}} =
             Findings.list(:global, %{source: "mcp"})

    assert {:ok, %{entries: review}} = Findings.evidence(:global, id, %{review: true})
    assert length(review) == 5
    assert Enum.all?(review, &(&1.mcp_release == "r-new"))

    assert {:ok, %{entries: original}} = Findings.evidence(:global, id, %{})
    assert Enum.frequencies_by(original, & &1.mcp_release) == %{"r-old" => 5}

    assert {:ok, %{entries: history}} = Findings.evidence(:global, id, %{history: true})

    assert Enum.frequencies_by(history, & &1.mcp_release) ==
             %{"r-fixed" => 5, "r-before-fix" => 5, "r-late" => 5}

    assert {:error, :invalid_finding_filter} =
             Findings.evidence(:global, id, %{history: true, review: true})

    already_verified = DateTime.add(next_cutoff, 5, :second)

    assert {:ok, %{findings: 0}} =
             query_profile(:retained_recurrence, 2, fn ->
               Findings.scan(:global, :mcp_parameter_error, window(already_verified, 1))
             end)

    assert {:ok, %{entries: preserved_review}} = Findings.evidence(:global, id, %{review: true})
    assert Enum.map(preserved_review, & &1.call_id) == Enum.map(review, & &1.call_id)

    append(late, DateTime.utc_now(), "success", nil, 1, "r-new")

    assert {:error, :finding_recurrence_unverified} =
             Findings.decide(:global, id, other_manager, :reopen, %{
               release: "r-new",
               expected_version: 1
             })

    final_cutoff = DateTime.add(next_cutoff, 20, :second)
    append(post_fix, final_cutoff, "rejected", "parameter", 5, "r-next")

    assert {:ok, %{findings: 0}} =
             Findings.scan(:global, :mcp_parameter_error, window(final_cutoff, 1))

    assert {:ok, %{entries: [%{status: "resolved", recurrence_release: "r-next"}]}} =
             Findings.list(:global, %{source: "mcp"})

    assert {:ok,
            %{
              status: "open",
              status_version: 2,
              disposition_release: "r-next",
              occurrences: 5,
              ratio_ppm: 1_000_000,
              recurrence_release: nil
            }} =
             Findings.decide(:global, id, other_manager, :reopen, %{
               release: "r-next",
               expected_version: 1
             })

    assert {:ok, %{entries: reopened, evidence_complete: true}} = Findings.evidence(:global, id, %{})
    assert Enum.frequencies_by(reopened, & &1.mcp_release) == %{"r-next" => 5}

    assert [
             %{
               status: "resolved",
               actor_id: ^manager_id,
               release: "r-fixed",
               evidence_snapshot: frozen
             },
             %{
               status: "open",
               actor_id: ^other_manager_id,
               release: "r-next",
               evidence_snapshot: promoted
             }
           ] = Repo.all(Ecto.Query.order_by(Disposition, :status_version))

    assert frozen["window_until"] == DateTime.to_iso8601(now)
    assert frozen["metrics"]["tool_calls"] == 35
    assert promoted["metrics"]["tool_calls"] == 5

    assert {:ok, %{status: "ignored", status_version: 3}} =
             Findings.decide(:global, id, manager, :ignore, %{
               release: "r-next",
               expected_version: 2
             })
  end

  test "both aggregate and per-release hits preserve the closed original snapshot" do
    manager = manager()

    now = DateTime.utc_now(:second)
    append(DateTime.add(now, -60, :second), now, "rejected", "parameter", 5, "r-old")
    assert {:ok, %{findings: 1}} = Findings.scan(:global, :mcp_parameter_error, window(now, 1))
    assert {:ok, %{entries: [%{finding_id: id}]}} = Findings.list(:global, %{source: "mcp"})

    assert {:ok, %{disposition_at: closed_at}} =
             Findings.decide(:global, id, manager, :ignore, %{
               release: "r-fixed",
               expected_version: 0
             })

    reopen_at = DateTime.add(closed_at, 5, :second)
    cutoff = DateTime.add(closed_at, 20, :second)
    append(reopen_at, cutoff, "rejected", "parameter", 5, "r-new")
    append(reopen_at, cutoff, "rejected", "parameter", 5, "r-old")
    append(reopen_at, cutoff, "rejected", "parameter", 4, "r-small")

    assert {:ok, %{findings: 1}} = Findings.scan(:global, :mcp_parameter_error, window(cutoff, 1))

    assert {:ok, %{entries: [%{occurrences: 5, recurrence_release: "r-new", window_until: ^now}]}} =
             Findings.list(:global, %{source: "mcp"})

    assert {:ok, %{entries: original, end_cursor: cursor}} =
             Findings.evidence(:global, id, %{first: 2})

    assert Enum.all?(original, &(&1.mcp_release == "r-old"))

    assert {:error, :invalid_finding_cursor} =
             Findings.evidence(:global, id, %{history: true, cursor: cursor})

    assert {:error, :invalid_finding_cursor} =
             Findings.evidence(:global, id, %{review: true, cursor: cursor})

    assert {:ok, %{entries: original_tail}} = Findings.evidence(:global, id, %{cursor: cursor})
    assert Enum.frequencies_by(original_tail, & &1.mcp_release) == %{"r-old" => 3}

    assert {:ok, %{entries: history}} = Findings.evidence(:global, id, %{history: true})
    assert Enum.frequencies_by(history, & &1.mcp_release) == %{"r-old" => 5}

    assert {:ok, %{entries: review}} = Findings.evidence(:global, id, %{review: true})
    assert Enum.frequencies_by(review, & &1.mcp_release) == %{"r-new" => 5}

    assert {:ok, %{snapshot_token: token}} =
             Findings.decide(:global, id, manager, :reopen, %{
               release: "r-new",
               expected_version: 1
             })

    assert {:ok,
            %{
              mcp_release: "r-new",
              entries: promoted,
              window_end: ^cutoff,
              visible_until: ^cutoff
            }} =
             Findings.evidence(:global, id, %{snapshot_token: token})

    assert Enum.map(promoted, & &1.call_id) == Enum.map(review, & &1.call_id)
    {:ok, _} = Findings.scan(:global, :mcp_parameter_error, window(DateTime.add(cutoff, 1), 1))

    assert {:error, :finding_snapshot_stale} =
             Findings.evidence(:global, id, %{snapshot_token: token})

    assert {:ok, %{mcp_release: nil, entries: all}} = Findings.evidence(:global, id, %{})
    assert length(all) == 19
  end

  for size <- [1, 10, 50] do
    @size size
    test "parameter recurrence uses a bounded number of Calls queries for #{size} closed groups" do
      manager = manager()
      now = DateTime.utc_now(:second)
      old = DateTime.add(now, -60, :second)

      for index <- 1..@size do
        append_group(old, now, "r-old", index)
      end

      assert {:ok, %{findings: @size}} =
               Findings.scan(:global, :mcp_parameter_error, window(now, 1))

      for finding <- Repo.all(Finding) do
        assert {:ok, %{status: "resolved"}} =
                 Findings.decide(:global, finding.finding_id, manager, :resolve, %{
                   release: "r-fixed",
                   expected_version: 0
                 })
      end

      cutoff = DateTime.add(now, 60, :second)
      recent = DateTime.add(now, 30, :second)

      for index <- 1..@size do
        append_group(recent, cutoff, "r-new", index)
      end

      assert {:ok, %{findings: @size}} =
               query_profile({:parameter_recurrence, @size}, 3, fn ->
                 Findings.scan(:global, :mcp_parameter_error, window(cutoff, 1))
               end)

      assert Enum.count(Repo.all(Finding), &(&1.recurrence_release == "r-new")) == @size
    end
  end

  defp manager do
    {:ok, user} = db_insert(:user)

    %GlobalPassport{}
    |> GlobalPassport.changeset(%{
      user_id: user.id,
      is_root: false,
      permissions: %{"mcp.insights.read" => true, "mcp.insights.manage" => true}
    })
    |> Repo.insert!()

    %GroupherServer.Auth.Actor{user: user}
  end

  defp append_group(occurred, ingested, release, index) do
    tools =
      ~w(current_user community_analysis_overview community_analysis_pages community_analysis_sources community_analysis_traffic)

    tool = Enum.at(tools, div(index - 1, 10))
    append(occurred, ingested, "rejected", "parameter", 5, release, "field-#{index}", tool)
  end

  test "release comparison measures the same parameter group and reports unavailable evidence" do
    now = DateTime.utc_now(:second)
    occurred = DateTime.add(now, -60, :second)
    append(occurred, now, "rejected", "parameter", 5, "r-before")
    append(occurred, now, "success", nil, 5, "r-before")
    append(occurred, now, "success", nil, 5, "r-after")
    append(occurred, now, "rejected", "authorization", 5, "r-after")

    assert {:ok, %{findings: 1}} =
             Findings.scan(:global, :mcp_parameter_error, window(now, 1))

    assert {:ok, %{entries: [%{finding_id: id}]}} = Findings.list(:global, %{source: "mcp"})

    assert {:ok,
            %{
              before: %{
                sample_size: 10,
                occurrences: 5,
                ratio_ppm: 500_000,
                threshold_met: true,
                evidence_status: "available"
              },
              after: %{
                sample_size: 10,
                occurrences: 0,
                ratio_ppm: 0,
                threshold_met: false,
                evidence_status: "available"
              }
            }} =
             query_profile(:parameter_release_comparison, 1, fn ->
               Findings.compare_releases(:global, id, "r-before", "r-after", window(now, 1))
             end)

    assert {:ok, %{after: %{sample_size: 0, threshold_met: nil, evidence_status: "insufficient"}}} =
             Findings.compare_releases(:global, id, "r-before", "missing", window(now, 1))

    assert {:ok, %{before: %{sample_size: nil, evidence_status: "expired"}}} =
             Findings.compare_releases(:global, id, "r-before", "r-after", window(now, 31))
  end

  test "platform Findings and evidence both enforce the MCP read permission" do
    {:ok, reader} = db_insert(:user)
    {:ok, community_admin} = db_insert(:user)
    {:ok, _} = mock_community(community_admin)

    grant =
      Repo.insert!(%GlobalPassport{
        user_id: reader.id,
        permissions: %{"mcp.insights.read" => true}
      })

    now = DateTime.utc_now(:second)
    current = DateTime.add(now, -60, :second)
    append(current, now, "rejected", "parameter", 5)

    assert {:ok, %{findings: 1}} =
             Monitor.finding_scan(:global, :mcp_parameter_error, window(now, 1))

    assert {:ok, %{findings: 0}} =
             Monitor.finding_scan(:global, :mcp_authorization_rate, window(now, 1))

    query = """
    { pagedMcpFindings { latestAnalyzedAt entries { findingId occurrences productLinks { href } } } }
    """

    result = Absinthe.run(query, Schema, context: %{cur_user: reader})

    assert {:ok,
            %{
              data: %{
                "pagedMcpFindings" => %{
                  "entries" => [%{"findingId" => id, "occurrences" => 5, "productLinks" => []}],
                  "latestAnalyzedAt" => latest
                }
              }
            }} = result

    assert is_binary(latest)

    categories = """
    query Categories($detector: String!) {
      pagedMcpFindings(detector: $detector) { entries { findingId } }
    }
    """

    assert {:ok, %{data: %{"pagedMcpFindings" => %{"entries" => [%{"findingId" => ^id}]}}}} =
             Absinthe.run(categories, Schema,
               context: %{cur_user: reader},
               variables: %{"detector" => "mcp_parameter_error"}
             )

    assert {:ok, %{data: %{"pagedMcpFindings" => %{"entries" => []}}}} =
             Absinthe.run(categories, Schema,
               context: %{cur_user: reader},
               variables: %{"detector" => "mcp_authorization_rate"}
             )

    evidence = """
    query Inspect($id: ID!, $token: String!) {
      mcpFinding(findingId: $id) { findingId ingestedBefore }
      mcpFindingEvidence(findingId: $id, snapshotToken: $token) { entries { summary { received } } }
    }
    """

    {:ok, detail} = Findings.detail(:global, id)
    variables = %{"id" => id, "token" => detail.snapshot_token}

    assert {:ok,
            %{
              data: %{
                "mcpFinding" => %{"findingId" => ^id},
                "mcpFindingEvidence" => %{"entries" => rows}
              }
            }} =
             Absinthe.run(evidence, Schema, context: %{cur_user: reader}, variables: variables)

    assert length(rows) == 5

    disposition = """
    mutation Resolve($id: ID!) {
      updateMcpFindingStatus(findingId: $id, status: RESOLVED, expectedVersion: 0, release: "r-fixed") {
        status statusVersion dispositionRelease
      }
    }
    """

    assert {:ok, %{errors: [_ | _]}} =
             Absinthe.run(disposition, Schema, context: %{cur_user: reader}, variables: variables)

    grant =
      grant
      |> Ecto.Changeset.change(
        permissions: %{"mcp.insights.read" => true, "mcp.insights.manage" => true}
      )
      |> Repo.update!()

    assert {:ok,
            %{
              data: %{
                "updateMcpFindingStatus" => %{
                  "status" => "RESOLVED",
                  "statusVersion" => 1,
                  "dispositionRelease" => "r-fixed"
                }
              }
            }} =
             Absinthe.run(disposition, Schema, context: %{cur_user: reader}, variables: variables)

    assert {:ok, %{errors: [_ | _]}} =
             Absinthe.run(evidence, Schema,
               context: %{cur_user: community_admin},
               variables: variables
             )

    Repo.delete!(grant)
    assert {:ok, %{errors: [_ | _]}} = Absinthe.run(query, Schema, context: %{cur_user: reader})
  end

  test "详情与证据之间发生检测时拒绝旧快照，刷新后可下钻新增调用" do
    {:ok, reader} = db_insert(:user)
    Repo.insert!(%GlobalPassport{user_id: reader.id, permissions: %{"mcp.insights.read" => true}})
    now = DateTime.utc_now(:second)
    earlier = DateTime.add(now, -60)
    append(DateTime.add(earlier, -10), earlier, "rejected", "parameter", 5, "r-old")
    {:ok, _} = Findings.scan(:global, :mcp_parameter_error, window(earlier, 1))
    {:ok, %{entries: [%{finding_id: id}]}} = Findings.list(:global, %{source: "mcp"})

    read = fn ->
      assert {:ok, %{data: %{"mcpFinding" => finding}}} =
               Absinthe.run(
                 "query($id: ID!) { mcpFinding(findingId: $id) { occurrences snapshotToken } }",
                 Schema,
                 context: %{cur_user: reader},
                 variables: %{"id" => id}
               )

      finding
    end

    evidence = fn token ->
      Absinthe.run(
        """
        query($id: ID!, $token: String!) {
          mcpFindingEvidence(findingId: $id, snapshotToken: $token) {
            windowStart windowEnd visibleUntil mcpRelease entries { callId mcpRelease }
          }
        }
        """,
        Schema,
        context: %{cur_user: reader},
        variables: %{"id" => id, "token" => token}
      )
    end

    assert %{"occurrences" => 5, "snapshotToken" => old} = read.()
    append(DateTime.add(now, -10), now, "rejected", "parameter", 5, "r-new")
    {:ok, _} = Findings.scan(:global, :mcp_parameter_error, window(now, 1))

    assert {:ok, %{errors: [%{extensions: %{code: "finding_snapshot_stale"}}]}} =
             query_profile(:stale, 0, fn -> evidence.(old) end)

    assert %{"occurrences" => 10, "snapshotToken" => fresh} = read.()

    assert {:ok, %{data: %{"mcpFindingEvidence" => page}}} =
             query_profile(:fresh, 1, fn -> evidence.(fresh) end)

    assert length(page["entries"]) == 10
    assert [%{"callId" => call_id, "mcpRelease" => "r-new"} | _] = page["entries"]
    filter = Map.take(page, ~w(windowStart windowEnd visibleUntil mcpRelease))

    assert {:ok, %{data: %{"mcpCall" => %{"callId" => ^call_id}}}} =
             Absinthe.run(
               "query($id: ID!, $filter: McpCallFilter!) { mcpCall(callId: $id, filter: $filter) { callId } }",
               Schema,
               context: %{cur_user: reader},
               variables: %{"id" => call_id, "filter" => filter}
             )
  end

  defp append(
         occurred,
         ingested,
         result,
         stage,
         count,
         release \\ nil,
         field \\ "dimension",
         tool \\ @tool
       ) do
    occurred_us = DateTime.to_unix(occurred, :microsecond)
    ingested = ingested |> DateTime.to_unix(:microsecond) |> DateTime.from_unix!(:microsecond)

    entries =
      for step <- 1..count do
        %{
          call_id: Ecto.UUID.generate(),
          tool: tool,
          transport: "http",
          occurred_at: DateTime.from_unix!(occurred_us + step, :microsecond),
          inserted_at: ingested,
          duration_ms: 1,
          result: result,
          failure_stage: stage,
          failure_field: if(stage == "parameter", do: field),
          error_code: fixture_error_code(stage),
          mcp_release: release,
          login: if(stage != "parameter", do: "fixture-user"),
          community_slug: if(stage != "parameter", do: "fixture-community")
        }
      end

    {^count, nil} =
      Repo.insert_all(
        Call,
        Enum.map(entries, &Map.put(&1, :environment, Findings.Window.environment()))
      )
  end

  defp fixture_error_code("parameter"), do: "invalid_enum"
  defp fixture_error_code("authorization"), do: "permission_denied"
  defp fixture_error_code(_), do: nil

  defp query_profile(label, count, execute) do
    id = make_ref()
    event = Repo.config()[:telemetry_prefix] ++ [:query]
    :ok = :telemetry.attach(id, event, &__MODULE__.capture_calls_sql/4, {self(), id})

    try do
      {total, result} = :timer.tc(execute)
      queries = query_samples(id, [])
      assert length(queries) == count

      if System.get_env("MCP_MONITOR_SQL_EVIDENCE") == "1" do
        IO.puts(
          "MCP_FINDING_SQL #{inspect(label)} total_us=#{total} calls_select_us=#{inspect(queries)}"
        )
      end

      result
    after
      :telemetry.detach(id)
    end
  end

  @doc false
  def capture_calls_sql(_, timing, %{query: query}, {owner, id}) when self() == owner do
    if String.starts_with?(query, "SELECT") and
         String.contains?(query, ~s(FROM "monitor"."mcp_calls")) do
      send(owner, {id, System.convert_time_unit(timing.query_time, :native, :microsecond)})
    end
  end

  def capture_calls_sql(_, _, _, _), do: :ok

  defp query_samples(id, acc) do
    receive do
      {^id, sample} -> query_samples(id, [sample | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp window(until, days) do
    %{
      from: DateTime.add(until, -days, :day),
      until: until,
      ingested_before: until,
      coverage: fn _, _ -> {:ok, :pass} end
    }
  end
end
