defmodule GroupherServerWeb.GraphQLPlaygroundTest do
  use ExUnit.Case, async: true

  import Phoenix.ConnTest
  import Plug.Conn

  @endpoint GroupherServerWeb.Endpoint
  @query "query PlaygroundProbe { __typename }"

  setup do
    event = [:absinthe, :execute, :operation, :start]
    id = make_ref()
    :ok = :telemetry.attach(id, event, &__MODULE__.observe_pipeline/4, self())
    on_exit(fn -> :telemetry.detach(id) end)
    :ok
  end

  test "renders the Playground without running an operation supplied in the URL" do
    conn =
      build_conn()
      |> put_req_header("accept", "text/html")
      |> get("/graphiql", %{"query" => @query})

    assert html_response(conn, 200) =~ ~s(endpoint: "/graphql")
    assert get_resp_header(conn, "cache-control") == ["no-store"]
    refute_received :graphql_execution

    assert %{"data" => %{"__typename" => "RootQueryType"}} =
             build_conn()
             |> post("/graphql", %{"query" => @query})
             |> json_response(200)

    assert_received :graphql_execution
  end

  test "rejects JSON, POST and the former forwarded subpath without executing" do
    assert_error_sent(406, fn ->
      build_conn()
      |> put_req_header("accept", "application/json")
      |> get("/graphiql", %{"query" => @query})
    end)

    conn = post(build_conn(), "/graphiql", %{"query" => @query})
    assert response(conn, 405) == ""
    assert get_resp_header(conn, "allow") == ["GET, HEAD"]
    assert get_resp_header(conn, "cache-control") == ["no-store"]

    assert response(post(build_conn(), "/graphiql/legacy", %{"query" => @query}), 404)

    refute_received :graphql_execution
  end

  test "serves IDE and execution contracts over the actual HTTP transport" do
    listener = start_supervised!({Bandit, plug: @endpoint, ip: {127, 0, 0, 1}, port: 0})
    {:ok, {_, port}} = ThousandIsland.listener_info(listener)
    origin = "http://127.0.0.1:#{port}"

    assert {:ok, %{status: 200, body: html}} =
             :get
             |> Finch.build(origin <> "/graphiql", [{"accept", "text/html"}])
             |> Finch.request(GroupherServer.Finch)

    assert html =~ ~s(endpoint: "/graphql")

    introspection =
      File.read!(
        Path.expand(
          "../../../../contracts/graphql/fixtures/playground-introspection.gql",
          __DIR__
        )
      )

    assert {:ok, %{status: 200, body: body}} =
             http_post(origin <> "/graphql", %{"query" => introspection})

    assert %{"data" => %{"__schema" => %{"queryType" => %{"name" => "RootQueryType"}}}} =
             Jason.decode!(body)

    assert {:ok, %{status: 200, body: body}} =
             http_post(origin <> "/graphql", %{"query" => @query})

    assert %{"data" => %{"__typename" => "RootQueryType"}} = Jason.decode!(body)

    assert {:ok, %{status: 405}} = http_post(origin <> "/graphiql", %{"query" => @query})
  end

  defp http_post(url, payload) do
    :post
    |> Finch.build(url, [{"content-type", "application/json"}], Jason.encode!(payload))
    |> Finch.request(GroupherServer.Finch)
  end

  def observe_pipeline(_event, _measurements, _metadata, owner) when owner == self() do
    send(owner, :graphql_execution)
  end

  def observe_pipeline(_event, _measurements, _metadata, _owner), do: :ok
end
