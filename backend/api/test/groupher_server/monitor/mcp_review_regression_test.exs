defmodule GroupherServer.Test.Monitor.McpReviewRegressionTest do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.{Auth, CMS, Monitor, Passport}
  alias Auth.Actor
  alias Monitor.Findings.{McpQuery, Window}
  alias Monitor.Mcp.Model.Call

  test "参数统计只执行一次调用读取，迟到提交不能让新工具只有分子" do
    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
      {:ok, user} = db_insert(:user)
      {:ok, community} = mock_community(user)
      now = DateTime.utc_now(:second)
      insert_call(community.id, now, "first")

      {:ok, window} =
        Window.new({:community, community.id}, %{from: DateTime.add(now, -300), until: now})

      owner = self()

      producer =
        Task.async(fn ->
          Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
            Repo.transaction(fn ->
              late = insert_call(community.id, now, "late")
              send(owner, {:late_inserted, self()})

              receive do
                :commit -> late
              end
            end)
          end)
        end)

      assert_receive {:late_inserted, writer}, 5000
      key = make_ref()
      Process.put(key, 0)

      Process.put({Repo, :scenario_query_observer}, fn op, query ->
        if op == :all and match?(%Ecto.Query{from: %{source: {"mcp_calls", _}}}, query) do
          n = Process.get(key)
          Process.put(key, n + 1)

          if n == 1 do
            send(writer, :commit)
            Task.await(producer)
          end
        end
      end)

      try do
        result = McpQuery.parameter_groups(window)
        assert Process.get(key) == 1
        assert result.sample_count == 1
        assert Enum.all?(result.groups, &(&1.occurrences <= &1.total))
        send(writer, :commit)
        assert {:ok, _} = Task.await(producer)
        Process.delete({Repo, :scenario_query_observer})
        assert McpQuery.parameter_groups(window).sample_count == 2
      after
        Process.delete({Repo, :scenario_query_observer})
        Process.delete(key)
        if Process.alive?(producer.pid), do: Task.shutdown(producer, :brutal_kill)
        import Ecto.Query
        Repo.delete_all(from(c in Call, where: c.community_id == ^community.id))
      end
    end)
  end

  test "发布后迟到的截止前调用不改变MCP原证据成员" do
    {:ok, user} = db_insert(:user)
    {:ok, community} = mock_community(user)
    now = DateTime.utc_now(:second)
    for _ <- 1..6, do: insert_call(community.id, now, "community_analysis_pages")
    opts = %{from: DateTime.add(now, -300), until: now, coverage: fn _, _ -> {:ok, :pass} end}
    assert {:ok, _} = Monitor.finding_scan({:community, community.id}, :mcp_parameter_error, opts)

    finding =
      Repo.get_by!(Monitor.Findings.Model.Finding,
        community_id: community.id,
        detector: "mcp_parameter_error"
      )

    assert {:ok, before} =
             Monitor.Findings.McpParameterError.evidence({:community, community.id}, finding, %{})

    assert before.evidence_complete

    late = insert_call(community.id, now, "community_analysis_pages")

    assert {:ok, after_page} =
             Monitor.Findings.McpParameterError.evidence({:community, community.id}, finding, %{})

    assert Enum.map(before.entries, & &1.call_id) == Enum.map(after_page.entries, & &1.call_id)
    refute Enum.any?(after_page.entries, &(&1.call_id == late.call_id))
    assert length(finding.evidence_refs) == finding.occurrences
  end

  test "MCP基础读者不能按login检索，附加用户检索权限才允许" do
    {:ok, user} = db_insert(:user)

    Repo.insert!(%Passport.Model.GlobalPassport{
      user_id: user.id,
      permissions: %{"mcp.insights.read" => true}
    })

    {:ok, facts} = Passport.global_scope(user)
    actor = %Actor{user: user}

    assert {:error, :permission_denied} =
             Monitor.mcp_view(:page, actor, :global, facts, %{login: "someone"}, %{})

    assert {:error, :permission_denied} =
             Monitor.visible_findings(:evidence, :global, "mcp", actor, facts, %{
               finding_id: Ecto.UUID.generate(),
               login: "someone"
             })

    passport = Repo.get_by!(Passport.Model.GlobalPassport, user_id: user.id)

    passport
    |> Ecto.Changeset.change(
      permissions: %{
        "mcp.insights.read" => true,
        "logger.platform.user.read" => true,
        "logger.platform.read" => true
      }
    )
    |> Repo.update!()

    {:ok, allowed} = Passport.global_scope(user)
    assert {:ok, _} = Monitor.mcp_view(:page, actor, :global, allowed, %{login: "someone"}, %{})

    assert {:ok, _} =
             Monitor.mcp_view(:overview, actor, :global, allowed, %{login: "someone"}, %{})

    assert {:ok, _} =
             Monitor.mcp_view(:feedback, actor, :global, allowed, %{login: "someone"}, %{})
  end

  test "社区MCP用户检索权限独立授予，A的许可不能读取B" do
    {:ok, owner} = db_insert(:user)
    {:ok, reader} = db_insert(:user)
    {:ok, a} = mock_community(owner)
    {:ok, b} = mock_community(owner)

    membership =
      Repo.insert!(%CMS.Model.CommunityAdmin{
        community_id: a.id,
        user_id: reader.id,
        is_lord: false,
        permissions: %{"mcp.community.read" => true}
      })

    actor = %Actor{user: reader}
    range = {:community, a.id}
    {:ok, basic} = CMS.community_passport_scope(reader, a)
    now = DateTime.utc_now(:second)
    call = insert_call(a.id, now, "community_analysis_pages")
    call |> Ecto.Changeset.change(login: "someone") |> Repo.update!()
    assert {:ok, %{entries: [_]}} = Monitor.mcp_view(:page, actor, range, basic, %{}, %{})

    for action <- [:page, :overview, :feedback, :read] do
      assert {:error, :permission_denied} =
               Monitor.mcp_view(action, actor, range, basic, %{login: "someone"}, %{
                 call_id: call.call_id
               })
    end

    assert {:error, :permission_denied} =
             Monitor.visible_findings(:evidence, range, "mcp", actor, basic, %{
               finding_id: Ecto.UUID.generate(),
               login: "someone"
             })

    membership
    |> Ecto.Changeset.change(
      permissions: %{
        "mcp.community.read" => true,
        "logger.read" => true,
        "logger.user.read" => true
      }
    )
    |> Repo.update!()

    {:ok, allowed} = CMS.community_passport_scope(reader, a)

    assert {:ok, %{entries: [%{call_id: id}]}} =
             Monitor.mcp_view(:page, actor, range, allowed, %{login: "someone"}, %{})

    assert id == call.call_id

    for action <- [:overview, :feedback] do
      assert {:ok, _} = Monitor.mcp_view(action, actor, range, allowed, %{login: "someone"}, %{})
    end

    assert {:ok, %{call_id: ^id}} =
             Monitor.mcp_view(:read, actor, range, allowed, %{login: "someone"}, %{call_id: id})

    assert {:error, :permission_denied} =
             Monitor.mcp_view(:page, actor, {:community, b.id}, allowed, %{login: "someone"}, %{})

    {:ok, b_facts} = CMS.community_passport_scope(reader, b)

    assert {:error, :permission_denied} =
             Monitor.mcp_view(:read, actor, {:community, b.id}, b_facts, %{login: "someone"}, %{
               call_id: id
             })
  end

  test "同窗口同cutoff证据成员变化使旧snapshot token失效" do
    finding = %Monitor.Findings.Model.Finding{
      finding_id: Ecto.UUID.generate(),
      detector_version: 2,
      status_version: 0,
      evidence_refs: [Ecto.UUID.generate()]
    }

    before = Monitor.Findings.Cursor.snapshot_token(finding)
    changed = %{finding | evidence_refs: [Ecto.UUID.generate() | finding.evidence_refs]}
    refute Monitor.Findings.Cursor.snapshot_token(changed) == before
    recurrence = %{finding | recurrence_snapshot: %{"evidence_refs" => [Ecto.UUID.generate()]}}
    refute Monitor.Findings.Cursor.snapshot_token(recurrence) == before
  end

  defp insert_call(id, now, tool) do
    at =
      DateTime.add(now, -60)
      |> DateTime.to_unix(:microsecond)
      |> DateTime.from_unix!(:microsecond)

    Repo.insert!(%Call{
      call_id: Ecto.UUID.generate(),
      environment: Window.environment(),
      community_id: id,
      tool: tool,
      result: "rejected",
      transport: "http",
      failure_stage: "parameter",
      failure_field: "arguments",
      error_code: "invalid_input",
      occurred_at: at,
      inserted_at: at,
      duration_ms: 1
    })
  end
end
