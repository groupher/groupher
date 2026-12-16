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
    assert_error_sent 406, fn ->
      build_conn()
      |> put_req_header("accept", "application/json")
      |> get("/graphiql", %{"query" => @query})
    end

    conn = post(build_conn(), "/graphiql", %{"query" => @query})
    assert response(conn, 405) == ""
    assert get_resp_header(conn, "allow") == ["GET, HEAD"]
    assert get_resp_header(conn, "cache-control") == ["no-store"]

    assert response(post(build_conn(), "/graphiql/legacy", %{"query" => @query}), 404)

    refute_received :graphql_execution
  end

  def observe_pipeline(_event, _measurements, _metadata, owner) when owner == self() do
    send(owner, :graphql_execution)
  end

  def observe_pipeline(_event, _measurements, _metadata, _owner), do: :ok
end
