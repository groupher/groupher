defmodule GroupherServerWeb.McpDiscoveryExperimentTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{Accounts, CMS, Monitor, Repo}
  alias Accounts.Model.CredentialGrant
  alias CMS.Model.CommunityAdmin
  alias GroupherServerWeb.McpGraphql.Quota
  alias GroupherServerWeb.Schema.PublicContract

  import Ecto.Query
  import Plug.Conn
  import Phoenix.ConnTest

  @endpoint GroupherServerWeb.Endpoint

  setup do
    settings = [
      mcp_graphql_enabled: true,
      mcp_discovery_experiment: true,
      mcp_channel_policy: %{}
    ]

    for {key, value} <- settings do
      previous = Application.get_env(:groupher_server, key)
      Application.put_env(:groupher_server, key, value)
      on_exit(fn -> Application.put_env(:groupher_server, key, previous) end)
    end

    listener =
      start_supervised!({Bandit, plug: GroupherServerWeb.Endpoint, ip: {127, 0, 0, 1}, port: 0})

    {:ok, {_, port}} = ThousandIsland.listener_info(listener)
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    %{endpoint: "http://127.0.0.1:#{port}/mcp/graphql", owner: owner, community: community}
  end

  test "discovery only admits reads even with both switches enabled" do
    key = :mcp_manual_commands_enabled
    previous = Application.fetch_env(:groupher_server, key)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:groupher_server, key, value)
        :error -> Application.delete_env(:groupher_server, key)
      end
    end)

    Application.put_env(:groupher_server, key, true)

    read =
      PublicContract.operations(GroupherServerWeb.Schema)[{:query, :mcp_community_capabilities}]

    assert read.experiment
    write = %{read | effect: :write}

    for type <- [:manual, :oauth] do
      assert PublicContract.admitted?(read, :mcp, type)
      refute PublicContract.admitted?(write, :mcp, type)
    end

    refute PublicContract.admitted?(read, :api, :manual)
    refute PublicContract.admitted?(write, :api, :manual)
    Application.put_env(:groupher_server, :mcp_discovery_experiment, false)
    refute PublicContract.admitted?(read, :mcp, :manual)
    refute PublicContract.admitted?(read, :mcp, :oauth)
  end

  test "discovery and business quota are independent in both directions", fixture do
    Application.put_env(:groupher_server, :mcp_channel_policy, %{
      requests_per_minute: 1,
      discovery_requests_per_minute: 1
    })

    for {mode, transport, discovery_count, business_count} <- [
          {"quotas", "stdio", 2, 1},
          {"business-first", "http", 1, 2}
        ] do
      {token, credential_id, grant_id} = issue(fixture)
      runner(fixture, token, mode, transport)

      assert Repo.get_by!(Quota, bucket_type: "discovery", bucket_id: credential_id).used ==
               discovery_count

      assert Repo.get_by!(Quota, bucket_type: "grant", bucket_id: grant_id).used == business_count
    end
  end

  test "discovery does not outlive current user permissions while the Grant remains", fixture do
    {token, credential_id, grant_id} = issue(fixture)
    runner(fixture, token, "discover", "http")

    from(a in CommunityAdmin,
      where: a.user_id == ^fixture.owner.id and a.community_id == ^fixture.community.id
    )
    |> Repo.update_all(set: [is_lord: false, permissions: %{}])

    assert Repo.get!(CredentialGrant, grant_id).permissions == %{"analysis.web.read" => true}
    runner(fixture, token, "revoked", "http")

    assert Repo.aggregate(
             from(event in Monitor.Access.Model.Event,
               where:
                 event.credential_id == ^credential_id and event.grant_id == ^grant_id and
                   event.result == "deny" and event.reason == "passport_denied"
             ),
             :count
           ) == 2
  end

  test "the internal operation is disabled by default and charges only its own bucket", fixture do
    {token, credential_id, grant_id} = issue(fixture)

    document =
      "query McpCommunityCapabilities($community: String!) { mcpCommunityCapabilities(community: $community) }"

    request = %{query: document, variables: %{community: fixture.community.slug}}

    operation = fn body ->
      build_conn()
      |> put_req_header("authorization", "Bearer #{token}")
      |> post("/mcp/graphql", body)
    end

    Application.put_env(:groupher_server, :mcp_discovery_experiment, false)
    assert json_response(operation.(request), 403)
    refute Repo.get_by(Quota, bucket_type: "discovery", bucket_id: credential_id)

    Application.put_env(:groupher_server, :mcp_discovery_experiment, true)

    assert json_response(operation.(%{request | variables: %{community: "unmatched"}}), 403)

    assert json_response(
             operation.(%{
               request
               | query:
                   String.replace(
                     document,
                     "mcpCommunityCapabilities",
                     "alias: mcpCommunityCapabilities"
                   )
             }),
             403
           )

    refute Repo.get_by(Quota, bucket_type: "discovery", bucket_id: credential_id)

    events = Repo.config()[:telemetry_prefix] ++ [:query]
    id = make_ref()
    owner = self()
    :ok = :telemetry.attach(id, events, &__MODULE__.capture_discovery_sql/4, {owner, id})

    try do
      {request_us, response} = :timer.tc(fn -> operation.(request) end)

      assert %{"data" => %{"mcpCommunityCapabilities" => ["analysis.web.read"]}} =
               json_response(response, 200)

      queries = collect_queries(id)

      assert Enum.count(queries, fn {statement, _} ->
               statement =~ ~s(INSERT INTO "accounts"."mcp_quota_buckets")
             end) == 1

      if System.get_env("MCP_DISCOVERY_SQL_EVIDENCE") == "1" do
        timings =
          Enum.map(queries, fn {statement, duration} ->
            tables = Regex.scan(~r/(?:FROM|JOIN|INTO|UPDATE) ("[^"]+"(?:\."[^"]+")?)/i, statement)
            {Enum.map(tables, &List.last/1), duration}
          end)

        IO.inspect(%{request_us: request_us, sql_count: length(timings), queries: timings},
          label: "MCP_DISCOVERY_SQL"
        )
      end
    after
      :telemetry.detach(id)
    end

    assert Repo.get_by!(Quota, bucket_type: "discovery", bucket_id: credential_id).used == 1
    refute Repo.get_by(Quota, bucket_type: "grant", bucket_id: grant_id)

    grant = Repo.get!(CredentialGrant, grant_id)
    Repo.update!(Ecto.Changeset.change(grant, permissions: %{}))

    assert %{"data" => %{"mcpCommunityCapabilities" => nil}, "errors" => [_ | _]} =
             json_response(operation.(request), 200)
  end

  @doc false
  def capture_discovery_sql(_, %{query_time: duration}, %{query: statement}, {owner, id})
      when self() == owner do
    send(owner, {id, statement, System.convert_time_unit(duration, :native, :microsecond)})
  end

  def capture_discovery_sql(_, _, _, _), do: :ok

  defp collect_queries(id) do
    receive do
      {^id, statement, duration} -> [{statement, duration} | collect_queries(id)]
    after
      0 -> []
    end
  end

  defp issue(fixture) do
    {:ok, %{token: token}} =
      Accounts.create_credential(
        :mcp,
        fixture.owner,
        "discovery experiment",
        [%{community_id: fixture.community.id, permissions: %{"analysis.web.read" => true}}],
        DateTime.add(DateTime.utc_now(), 3600),
        Ecto.UUID.generate()
      )

    {:ok, credential} = Accounts.verify_mcp_credential(token)
    [grant] = credential.grants
    {token, credential.id, grant.id}
  end

  defp runner(fixture, token, mode, transport) do
    {output, status} =
      System.cmd("bun", ["test/discovery-local.ts", mode, transport],
        cd: Path.expand("../../../mcp", __DIR__),
        stderr_to_stdout: true,
        env: [
          {"MCP_TEST_ENDPOINT", fixture.endpoint},
          {"MCP_TEST_COMMUNITY", fixture.community.slug},
          {"MCP_TEST_TOKEN", token}
        ]
      )

    assert status == 0, output
  end
end
