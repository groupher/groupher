defmodule GroupherServerWeb.McpOAuthE2eTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.Accounts.Profiles.BrowserSessions
  alias GroupherServer.Accounts.Model.Credential
  alias GroupherServer.Analysis.Web.Provision
  alias GroupherServer.Passport.Model.GlobalPassport
  alias GroupherServer.Repo
  alias GroupherServerWeb.ServiceAuth.Verifier

  import Ecto.Query
  import Plug.Conn

  defmodule AnalyticsAdapter do
    @behaviour Tesla.Adapter

    @impl true
    def call(%Tesla.Env{method: :get, url: url} = env, websites) do
      case URI.parse(url) do
        %URI{host: "analysis.groupher.com", path: "/api/websites/" <> resource} ->
          [website, endpoint] = String.split(resource, "/", parts: 2)
          bearer = Tesla.get_header(env, "x-umami-api-key")

          if website in websites and bearer == "observer-analysis-fixture" do
            {:ok, %Tesla.Env{env | status: 200, body: response(endpoint)}}
          else
            {:error, :unexpected_analytics_scope}
          end

        _ ->
          {:error, :unexpected_analytics_request}
      end
    end

    defp response("stats"), do: %{"pageviews" => %{"value" => 11, "prev" => 7}}
    defp response("pageviews"), do: []
    defp response("active"), do: %{"visitors" => 2}
    defp response("metrics/expanded"), do: []
    defp response("sessions/weekly"), do: []
  end

  # This Plug is mounted only on the test listener. It advances one fixture's
  # expiry without adding a product endpoint or waiting for the normal TTL.
  def init(options), do: options

  def call(%{method: "POST", path_info: ["_mcp_test", "expire", raw_id]} = conn, opts) do
    {owner_id, fixture_key} = opts

    with [^fixture_key] <- get_req_header(conn, "x-mcp-test-key"),
         {id, ""} when id > 0 <- Integer.parse(raw_id) do
      expired_at = DateTime.utc_now() |> DateTime.add(-60, :second) |> DateTime.truncate(:second)

      {updated, _} =
        Repo.update_all(
          from(c in Credential,
            where: c.id == ^id and c.user_id == ^owner_id and c.mode == :mcp and c.type == :oauth
          ),
          set: [expires_at: expired_at]
        )

      send_resp(conn, if(updated == 1, do: 204, else: 404), "")
    else
      _ -> send_resp(conn, 404, "")
    end
  end

  def call(conn, _opts), do: GroupherServerWeb.Endpoint.call(conn, [])

  @tag timeout: 60_000
  test "a local OAuth client consents, calls Phoenix and loses access after revocation" do
    {:ok, user} = db_insert(:user)
    Repo.insert!(%GlobalPassport{user_id: user.id, permissions: %{"mcp.insights.read" => true}})
    {:ok, community} = mock_community(user)
    {:ok, other_community} = mock_community(user)
    analytics_fixture([community, other_community])
    {:ok, session} = BrowserSessions.create(user)
    {:ok, second} = db_insert(:user)
    {:ok, _} = mock_community(second)
    {:ok, second_session} = BrowserSessions.create(second)
    key = JOSE.JWK.generate_key({:rsa, 2048})
    {_, private_key} = JOSE.JWK.to_map(key)
    {_, public_key} = key |> JOSE.JWK.to_public() |> JOSE.JWK.to_map()
    previous = Application.get_env(:groupher_server, Verifier)
    enabled = Application.fetch_env!(:groupher_server, :mcp_graphql_enabled)

    Application.put_env(:groupher_server, Verifier,
      issuer: "https://auth.test",
      jwks: %{"keys" => [Map.put(public_key, "kid", "local")]}
    )

    Application.put_env(:groupher_server, :mcp_graphql_enabled, true)

    on_exit(fn ->
      Application.put_env(:groupher_server, Verifier, previous)
      Application.put_env(:groupher_server, :mcp_graphql_enabled, enabled)
    end)

    fixture_key = :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)

    listener =
      start_supervised!(
        {Bandit, plug: {__MODULE__, {user.id, fixture_key}}, ip: {127, 0, 0, 1}, port: 0}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(listener)
    subject = String.replace_prefix(Accounts.Profiles.delegation_subject(user), "user:", "")
    telemetry_id = make_ref()

    :ok =
      :telemetry.attach(
        telemetry_id,
        Repo.config()[:telemetry_prefix] ++ [:query],
        fn _, timing, %{query: query}, test_pid ->
          if String.contains?(query, ~s(FROM "accounts"."credentials" AS)) and
               String.contains?(query, ~s(JOIN "accounts"."users" AS)) do
            send(test_pid, {:mcp_authorization_query, timing.query_time})
          end
        end,
        self()
      )

    on_exit(fn -> :telemetry.detach(telemetry_id) end)

    {output, status} =
      System.cmd("pnpm", ["test:oauth"],
        cd: Path.expand("../../../mcp", __DIR__),
        stderr_to_stdout: true,
        env: [
          {"MCP_E2E_PHOENIX", "http://127.0.0.1:#{port}"},
          {"MCP_E2E_FEEDBACK", "true"},
          {"MCP_E2E_FIXTURE_KEY", fixture_key},
          {"MCP_E2E_SIGNER", Jason.encode!(private_key)},
          {"MCP_E2E_SUBJECT", subject},
          {"MCP_E2E_SESSION", "groupher-auth.token=#{session.access_token}"},
          {"MCP_E2E_COMMUNITY", community.slug},
          {"MCP_E2E_OTHER_COMMUNITY", other_community.slug},
          {"MCP_E2E_LOGIN", user.login},
          {"MCP_E2E_SECOND_SESSION", "groupher-auth.token=#{second_session.access_token}"},
          {"MCP_E2E_SECOND_SUBJECT",
           String.replace_prefix(Accounts.Profiles.delegation_subject(second), "user:", "")},
          {"MCP_E2E_SECOND_LOGIN", second.login}
        ]
      )

    assert status == 0, output
    assert output =~ "Independent Auth HTTP token exchange passed"
    assert output =~ "Expired Phoenix credential rejected and fresh authorization succeeded"
    assert output =~ "Worker/KV OAuth consent"
    assert output =~ "Worker Observer ingestion and authorized Phoenix trace read passed"
    assert output =~ "Phoenix feedback pending, accepted, duplicate and authorized read passed"
    assert_received {:mcp_authorization_query, duration}
    assert is_integer(duration)
  end

  defp analytics_fixture(communities) do
    web_analysis = Application.get_env(:groupher_server, :web_analysis)
    adapter = Application.get_env(:tesla, :adapter)

    websites =
      Enum.map(communities, fn community ->
        {:ok, dashboard} = Provision.dashboard_for(community)
        website = Ecto.UUID.generate()
        dashboard |> Ecto.Changeset.change(umami_website_id: website) |> Repo.update!()
        website
      end)

    Application.put_env(:groupher_server, :web_analysis, api_token: "observer-analysis-fixture")
    Application.put_env(:tesla, :adapter, {AnalyticsAdapter, websites})

    on_exit(fn ->
      restore_env(:groupher_server, :web_analysis, web_analysis)
      restore_env(:tesla, :adapter, adapter)
    end)
  end

  defp restore_env(app, key, nil), do: Application.delete_env(app, key)
  defp restore_env(app, key, value), do: Application.put_env(app, key, value)
end
