defmodule GroupherServerWeb.MonitorReviewScopeTest do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.{Monitor, Passport}
  alias Monitor.Findings.{Window, Model.DetectorState}
  alias GroupherServerWeb.Schema

  setup do
    previous = Application.fetch_env(:groupher_server, :monitor_environment)

    Application.put_env(
      :groupher_server,
      :monitor_environment,
      "scope-review-" <> Ecto.UUID.generate()
    )

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:groupher_server, :monitor_environment, value)
        :error -> Application.delete_env(:groupher_server, :monitor_environment)
      end
    end)

    :ok
  end

  test "nested MCP detection timestamps use each authorized parent scope" do
    {:ok, owner} = db_insert(:user)
    {:ok, a} = mock_community(owner)
    {:ok, b} = mock_community(owner)
    {:ok, c} = mock_community(owner)
    {:ok, platform} = db_insert(:user)
    {:ok, outsider} = db_insert(:user)

    Repo.insert!(%Passport.Model.GlobalPassport{
      user_id: platform.id,
      permissions: %{"mcp.insights.read" => true}
    })

    now = DateTime.utc_now(:second)

    for {scope, offset} <- [{:global, -10}, {{:community, a.id}, -20}, {{:community, b.id}, -30}],
        detector <- ["mcp_parameter_error", "mcp_authorization_rate"] do
      {:ok, identity} = Window.identity(scope)

      Repo.insert!(
        struct(
          DetectorState,
          Map.merge(identity, %{
            detector: detector,
            detector_version: 1,
            succeeded_at: DateTime.add(now, offset)
          })
        )
      )
    end

    for {community, offset} <- [{a, -20}, {b, -30}] do
      query = "{pagedCommunityMcpFindings(community: \"#{community.slug}\"){latestAnalyzedAt}}"

      assert {:ok, %{data: %{"pagedCommunityMcpFindings" => %{"latestAnalyzedAt" => time}}}} =
               Absinthe.run(query, Schema, context: %{cur_user: owner})

      assert time == DateTime.to_iso8601(DateTime.add(now, offset))
      overview = "{communityMcpOverview(community: \"#{community.slug}\"){latestAnalyzedAt}}"

      assert {:ok, %{data: %{"communityMcpOverview" => %{"latestAnalyzedAt" => ^time}}}} =
               Absinthe.run(overview, Schema, context: %{cur_user: owner})

      assert {:ok, %{errors: [_ | _]}} =
               Absinthe.run(query, Schema, context: %{cur_user: outsider})
    end

    query = "{pagedCommunityMcpFindings(community: \"#{c.slug}\"){latestAnalyzedAt}}"

    assert {:ok, %{data: %{"pagedCommunityMcpFindings" => %{"latestAnalyzedAt" => nil}}}} =
             Absinthe.run(query, Schema, context: %{cur_user: owner})

    assert {:ok, %{data: %{"pagedMcpFindings" => %{"latestAnalyzedAt" => time}}}} =
             Absinthe.run("{pagedMcpFindings{latestAnalyzedAt}}", Schema,
               context: %{cur_user: platform}
             )

    assert time == DateTime.to_iso8601(DateTime.add(now, -10))
  end
end
