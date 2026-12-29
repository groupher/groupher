defmodule GroupherServerWeb.ApiFindingsScopeMatrixTest do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.{CMS, Monitor, Passport}
  alias Monitor.API.Model.Request
  alias Monitor.Findings.Model.Finding
  alias GroupherServerWeb.Schema

  setup do
    saved = Application.fetch_env(:groupher_server, :monitor_environment)

    Application.put_env(
      :groupher_server,
      :monitor_environment,
      "api-matrix-" <> Ecto.UUID.generate()
    )

    on_exit(fn ->
      case saved do
        {:ok, value} -> Application.put_env(:groupher_server, :monitor_environment, value)
        :error -> Application.delete_env(:groupher_server, :monitor_environment)
      end
    end)

    {:ok, owner} = db_insert(:user)
    {:ok, a} = mock_community(owner)
    {:ok, b} = mock_community(owner)
    {:ok, reader_a} = db_insert(:user)
    {:ok, reader_b} = db_insert(:user)
    {:ok, platform} = db_insert(:user)
    {:ok, outsider} = db_insert(:user)

    for {reader, community} <- [{reader_a, a}, {reader_b, b}] do
      Repo.insert!(
        CMS.Model.CommunityAdmin.changeset(%CMS.Model.CommunityAdmin{}, %{
          user_id: reader.id,
          community_id: community.id,
          permissions: %{"api.monitor.read" => true}
        })
      )
    end

    Repo.insert!(%Passport.Model.GlobalPassport{
      user_id: platform.id,
      permissions: %{"api.monitor.platform.read" => true}
    })

    now = DateTime.utc_now(:second)
    base = DateTime.add(now, -1800)

    records =
      for community <- [a, b], into: %{} do
        rows =
          for _ <- 1..30 do
            Repo.insert!(%Request{
              request_id: Ecto.UUID.generate(),
              environment: Monitor.Findings.Window.environment(),
              community_id: community.id,
              occurred_at: DateTime.add(base, -100),
              completed_at: DateTime.add(base, -99),
              status: 503,
              duration_ms: 42,
              execution_status: "unknown",
              operation_type: "query.analysis_trends_overview"
            })
          end

        {community.id, hd(rows).request_id}
      end

    findings =
      for range <- [{:community, a.id}, {:community, b.id}, :global], into: %{} do
        for until <- [base, DateTime.add(base, 300)] do
          assert {:ok, _} =
                   Monitor.finding_scan(range, :api_server_error_rate, %{
                     from: DateTime.add(until, -900),
                     until: until,
                     ingested_before: now,
                     coverage: fn _, _ -> {:ok, :pass} end
                   })
        end

        {:ok, identity} = Monitor.Findings.Window.identity(range)

        finding =
          Repo.get_by!(Finding,
            environment: identity.environment,
            scope_key: identity.scope_key,
            source: "api"
          )

        {range, finding}
      end

    own = findings[{:community, a.id}]

    foreign_source =
      Repo.insert!(%{
        own
        | finding_id: Ecto.UUID.generate(),
          source: "mcp",
          detector: "mcp_parameter_error"
      })

    %{
      a: a,
      b: b,
      reader_a: reader_a,
      reader_b: reader_b,
      platform: platform,
      outsider: outsider,
      records: records,
      findings: findings,
      foreign_source: foreign_source
    }
  end

  test "API 六个 Findings roots 和独立 groups 在两社区及平台权限下隔离", ctx do
    for {user, community} <- [{ctx.reader_a, ctx.a}, {ctx.reader_b, ctx.b}] do
      scope = {:community, community.slug}
      expected = ctx.findings[{:community, community.id}]

      assert {:ok, %{data: %{"value" => %{"total" => 1, "entries" => [finding]}}}} =
               run(root(:list, scope), user)

      assert finding["findingId"] == expected.finding_id
      assert finding["source"] == "api"

      assert {:ok, %{data: %{"value" => %{"findingId" => id}}}} =
               run(root(:detail, scope, expected.finding_id), user)

      assert id == expected.finding_id
      assert {:ok, %{data: %{"value" => %{"total" => 1}}}} = run(root(:groups, scope), user)

      assert {:ok, %{data: %{"value" => %{"entries" => entries}}}} =
               run(root(:evidence, scope, id, finding["snapshotToken"]), user)

      assert length(entries) == 30

      assert Enum.all?(
               entries,
               &(&1["recordType"] == "REQUESTS" and &1["detectedRecord"]["status"] == 503)
             )

      assert_denied(run(root(:list, :global), user))
    end

    global = ctx.findings[:global]

    assert {:ok, %{data: %{"value" => %{"total" => 1, "entries" => [finding]}}}} =
             run(root(:list, :global), ctx.platform)

    assert finding["findingId"] == global.finding_id

    assert {:ok, %{data: %{"value" => %{"findingId" => id}}}} =
             run(root(:detail, :global, global.finding_id), ctx.platform)

    assert id == global.finding_id

    assert {:ok, %{data: %{"value" => %{"total" => 1}}}} =
             run(root(:groups, :global), ctx.platform)

    assert {:ok, %{data: %{"value" => %{"entries" => entries}}}} =
             run(root(:evidence, :global, id, finding["snapshotToken"]), ctx.platform)

    assert length(entries) == 50

    assert_denied(
      run(root(:detail, :global, ctx.findings[{:community, ctx.a.id}].finding_id), ctx.platform)
    )
  end

  test "Finding→Evidence→Record 对同一社区、来源和 snapshot 均重新授权", ctx do
    finding_a = ctx.findings[{:community, ctx.a.id}]
    finding_b = ctx.findings[{:community, ctx.b.id}]
    scope_a = {:community, ctx.a.slug}
    scope_b = {:community, ctx.b.slug}

    assert {:ok, %{data: %{"value" => %{"entries" => [listed]}}}} =
             run(root(:list, scope_a), ctx.reader_a)

    for kind <- [:list, :detail, :evidence, :groups] do
      query = root(kind, scope_a, finding_a.finding_id, listed["snapshotToken"])
      assert_denied(run(query, ctx.reader_b))
      assert_denied(run(query, ctx.platform))
      assert_denied(run(query, ctx.outsider))
    end

    for kind <- [:detail, :evidence] do
      assert_denied(
        run(root(kind, scope_a, finding_b.finding_id, listed["snapshotToken"]), ctx.reader_a)
      )

      assert_denied(
        run(
          root(kind, scope_a, ctx.foreign_source.finding_id, listed["snapshotToken"]),
          ctx.reader_a
        )
      )

      assert_denied(
        run(root(kind, scope_b, finding_a.finding_id, listed["snapshotToken"]), ctx.reader_b)
      )
    end

    assert {:ok, %{data: %{"value" => %{"record" => %{"recordId" => record_id}}}}} =
             run(record(scope_a, ctx.records[ctx.a.id]), ctx.reader_a)

    assert record_id == ctx.records[ctx.a.id]
    assert_denied(run(record(scope_a, ctx.records[ctx.b.id]), ctx.reader_a))
    assert_denied(run(record(scope_b, ctx.records[ctx.a.id]), ctx.reader_b))
    assert_denied(run(record(scope_a, ctx.records[ctx.a.id]), ctx.platform))
    assert_denied(run(record(scope_a, ctx.records[ctx.a.id]), ctx.outsider))

    assert {:ok, %{data: %{"value" => %{"record" => %{"recordId" => ^record_id}}}}} =
             run(record(:global, record_id), ctx.platform)

    assert_denied(run(record(:global, record_id), ctx.reader_a))

    for kind <- [:list, :detail, :evidence, :groups] do
      assert_denied(
        run(
          root(kind, :global, ctx.findings[:global].finding_id, listed["snapshotToken"]),
          ctx.outsider
        )
      )
    end
  end

  test "单来源 API 读权限不能读取 MCP、Logs 或借用全局权限进入社区", ctx do
    community = Jason.encode!(ctx.a.slug)

    for query <- [
          "{pagedCommunityMcpFindings(community:#{community}){total}}",
          "{pagedCommunityFindings(community:#{community}){total}}"
        ] do
      assert_denied(run(query, ctx.reader_a))
      assert_denied(run(query, ctx.platform))
    end

    assert_denied(run("{pagedMcpFindings{total}}", ctx.platform))
    assert_denied(run(root(:list, {:community, ctx.a.slug}), ctx.platform))
  end

  defp root(kind, scope, id \\ nil, token \\ nil) do
    {prefix, community} = scope_args(scope)

    name =
      case kind do
        :list -> "paged#{prefix}ApiFindings"
        :detail -> "#{lower(prefix)}ApiFinding"
        :evidence -> "#{lower(prefix)}ApiFindingEvidence"
        :groups -> "#{lower(prefix)}ApiFindingGroups"
      end

    specific =
      case kind do
        :list ->
          []

        :groups ->
          []

        :detail ->
          ["findingId:#{Jason.encode!(id)}"]

        :evidence ->
          ["findingId:#{Jason.encode!(id)}", "snapshotToken:#{Jason.encode!(token)}", "first:50"]
      end

    args =
      case community ++ specific do
        [] -> ""
        values -> "(" <> Enum.join(values, ",") <> ")"
      end

    fields =
      case kind do
        :list ->
          "total entries{findingId source snapshotToken category severity impact{unit}}"

        :detail ->
          "findingId source snapshotToken"

        :groups ->
          "total groups{period count}"

        :evidence ->
          "hasNextPage endCursor entries{recordId recordType occurredAt status detectedAt recheckedAt detectedRecord{recordId recordType occurredAt status}}"
      end

    "{value:#{name}#{args}{#{fields}}}"
  end

  defp record(scope, id) do
    {prefix, community} = scope_args(scope)
    args = Enum.join(community ++ ["recordType:REQUESTS", "recordId:#{Jason.encode!(id)}"], ",")
    "{value:#{lower(prefix)}ApiObservation(#{args}){record{recordId}}}"
  end

  defp scope_args(:global), do: {"Platform", []}
  defp scope_args({:community, slug}), do: {"Community", ["community:#{Jason.encode!(slug)}"]}
  defp lower("Platform"), do: "platform"
  defp lower("Community"), do: "community"
  defp run(query, user), do: Absinthe.run(query, Schema, context: %{cur_user: user})

  defp assert_denied({:ok, %{errors: [_ | _] = errors}}) do
    refute Enum.any?(errors, fn error ->
             String.contains?(error.message, [
               "Cannot query field",
               "Unknown argument",
               "Syntax Error"
             ])
           end)
  end

  defp assert_denied(result) do
    flunk("expected authorization/scope rejection, got #{inspect(result)}")
  end
end
