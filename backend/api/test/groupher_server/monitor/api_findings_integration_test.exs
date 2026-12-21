defmodule GroupherServer.Test.Monitor.ApiFindingsIntegrationTest do
  use GroupherServer.TestMate, async: false
  import Ecto.Query
  alias GroupherServer.{Auth, CMS, Monitor}
  alias Monitor.API.Model.Request
  alias Monitor.Findings.Model.Finding

  test "实际发布连续两窗创建、缺窗不拼接恢复、两窗明确恢复并保留身份" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    range = {:community, community.id}
    now = DateTime.utc_now(:second)
    base = DateTime.add(now, -1800)
    rows(community.id, DateTime.add(base, -100), 503)

    scan = fn until ->
      Monitor.finding_scan(range, :api_server_error_rate, %{
        from: DateTime.add(until, -900),
        until: until,
        ingested_before: now,
        coverage: fn _, _ -> {:ok, :pass} end
      })
    end

    query =
      from(f in Finding,
        where: f.community_id == ^community.id and f.detector == "api_server_error_rate"
      )

    assert {:ok, _} = scan.(base)
    refute Repo.exists?(query)
    assert {:ok, _} = scan.(DateTime.add(base, 300))
    first = Repo.one!(query)
    assert first.active
    assert first.occurrences == 30
    {:ok, facts} = CMS.community_passport_scope(owner, community)
    actor = %Auth.Actor{user: owner}

    assert {:ok, %{entries: [%{category: :api_server, impact: %{unit: :requests}}]}} =
             Monitor.visible_findings(:list, range, "api", actor, facts, %{})

    assert {:error, :permission_denied} =
             Monitor.visible_findings(:list, :global, "api", actor, facts, %{})

    rows(community.id, DateTime.add(base, 1100), 200)
    assert {:ok, _} = scan.(DateTime.add(base, 1200))
    assert Repo.one!(query).active
    assert {:ok, _} = scan.(DateTime.add(base, 1500))
    last = Repo.one!(query)
    refute last.active
    assert last.finding_id == first.finding_id
  end

  test "其余三类实际发布及恢复共享生命周期但保留独立分母" do
    for {type, detector} <- [
          {:execution, :api_execution_failure_rate},
          {:authorization, :api_authorization_rate},
          {:slow, :api_slow_request}
        ] do
      {:ok, owner} = db_insert(:user)
      {:ok, community} = mock_community(owner)
      now = DateTime.utc_now(:second)
      base = DateTime.add(now, -1800)
      samples(community.id, DateTime.add(base, -100), type, true)

      scan = fn until ->
        Monitor.finding_scan({:community, community.id}, detector, %{
          from: DateTime.add(until, -900),
          until: until,
          ingested_before: now,
          coverage: fn _, _ -> {:ok, :pass} end
        })
      end

      query =
        from(f in Finding,
          where: f.community_id == ^community.id and f.detector == ^Atom.to_string(detector)
        )

      assert {:ok, _} = scan.(base)
      refute Repo.exists?(query)
      assert {:ok, _} = scan.(DateTime.add(base, 300))
      first = Repo.one!(query)
      assert first.active
      assert first.metrics["sample_count"] == 30
      samples(community.id, DateTime.add(base, 1100), type, false)
      assert {:ok, _} = scan.(DateTime.add(base, 1200))
      assert Repo.one!(query).active
      assert {:ok, _} = scan.(DateTime.add(base, 1500))
      last = Repo.one!(query)
      refute last.active
      assert last.finding_id == first.finding_id
    end
  end

  test "长期持续的问题按当前冻结成员判断证据留存，不按首次命中年龄", _ctx do
    saved = Application.fetch_env(:groupher_server, :monitor_environment)

    Application.put_env(
      :groupher_server,
      :monitor_environment,
      "current-evidence-" <> Ecto.UUID.generate()
    )

    on_exit(fn ->
      case saved do
        {:ok, value} -> Application.put_env(:groupher_server, :monitor_environment, value)
        :error -> Application.delete_env(:groupher_server, :monitor_environment)
      end
    end)

    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)

    Repo.insert!(%GroupherServer.Passport.Model.GlobalPassport{
      user_id: owner.id,
      is_root: true,
      permissions: %{}
    })

    {:ok, global} = GroupherServer.Passport.global_scope(owner)
    {:ok, local} = CMS.community_passport_scope(owner, community)
    now = DateTime.utc_now(:second)
    base = DateTime.add(now, -1800)
    rows(community.id, DateTime.add(base, -100), 503)
    old = DateTime.add(now, -31, :day)

    for {range, facts} <- [{:global, global}, {{:community, community.id}, local}] do
      scan = fn until ->
        Monitor.finding_scan(range, :api_server_error_rate, %{
          from: DateTime.add(until, -900),
          until: until,
          ingested_before: now,
          coverage: fn _, _ -> {:ok, :pass} end
        })
      end

      assert {:ok, _} = scan.(base)
      assert {:ok, _} = scan.(DateTime.add(base, 300))
      scope_key = if range == :global, do: "global", else: "community:#{community.id}"

      finding =
        Repo.get_by!(Finding,
          environment: Monitor.Findings.Window.environment(),
          scope_key: scope_key,
          detector: "api_server_error_rate"
        )

      finding |> Ecto.Changeset.change(first_seen_at: old) |> Repo.update!()
      assert {:ok, _} = scan.(DateTime.add(base, 600))

      finding =
        Repo.get_by!(Finding, finding_id: finding.finding_id, environment: finding.environment)

      assert finding.first_seen_at == old
      actor = %Auth.Actor{user: owner}

      assert {:ok, %{entries: [listed]}} =
               Monitor.visible_findings(:list, range, "api", actor, facts, %{})

      opts = %{finding_id: listed.finding_id, snapshot_token: listed.snapshot_token, first: 50}
      assert {:ok, page} = Monitor.visible_findings(:evidence, range, "api", actor, facts, opts)
      assert length(page.entries) == 30
      refute page.evidence_expired
      [ref | _] = finding.evidence_refs
      row = Repo.get!(Request, finding.evidence_metadata[ref]["record_id"])
      aged = row |> Ecto.Changeset.change(occurred_at: old) |> Repo.update!()

      assert {:ok, expired} =
               Monitor.visible_findings(:evidence, range, "api", actor, facts, opts)

      assert expired.evidence_expired
      assert length(expired.entries) == 29
      aged |> Ecto.Changeset.change(occurred_at: DateTime.add(base, -100)) |> Repo.update!()
    end
  end

  defp samples(community, at, :authorization, failed?) do
    for _ <- 1..30 do
      Repo.insert!(%Monitor.Access.Model.Event{
        request_id: Ecto.UUID.generate(),
        environment: Monitor.Findings.Window.environment(),
        community_id: community,
        inserted_at: at,
        mode: :api,
        type: :manual,
        credential_id: 9001,
        transport: :http,
        stage: "field_authorization",
        action: "analysis.web.read",
        result: if(failed?, do: "deny", else: "allow")
      })
    end
  end

  defp samples(community, at, type, failed?) do
    for _ <- 1..30 do
      Repo.insert!(%Request{
        request_id: Ecto.UUID.generate(),
        environment: Monitor.Findings.Window.environment(),
        community_id: community,
        occurred_at: at,
        completed_at: DateTime.add(at, 1),
        status: 200,
        duration_ms: if(type == :slow and failed?, do: 1001, else: 1000),
        execution_status:
          if(type == :execution and failed?, do: "partial_failed", else: "succeeded"),
        operation_type: "query.analysis_trends_overview"
      })
    end
  end

  defp rows(community, at, status) do
    for _ <- 1..30 do
      Repo.insert!(%Request{
        request_id: Ecto.UUID.generate(),
        environment: Monitor.Findings.Window.environment(),
        community_id: community,
        occurred_at: at,
        completed_at: DateTime.add(at, 1),
        status: status,
        duration_ms: 1,
        execution_status: if(status == 200, do: "succeeded", else: "unknown"),
        operation_type: "query.analysis_trends_overview"
      })
    end
  end
end
