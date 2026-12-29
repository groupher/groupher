defmodule GroupherServerWeb.GraphQLTransportTest do
  use ExUnit.Case, async: true

  import Phoenix.ConnTest
  import Plug.Conn

  alias GroupherServerWeb.GraphQL.Limits

  @endpoint GroupherServerWeb.Endpoint
  @read "query Read { __typename }"
  @write "mutation Write { updateProfile(profile: {}) { login } }"
  @read_params %{"query" => @read}
  @write_params %{"query" => @write}
  @typename %{"data" => %{"__typename" => "RootQueryType"}}

  setup do
    event = [:absinthe, :execute, :operation, :start]
    id = make_ref()
    sql = GroupherServer.Repo.config()[:telemetry_prefix] ++ [:query]
    :ok = :telemetry.attach_many(id, [event, sql], &__MODULE__.observe_pipeline/4, self())
    on_exit(fn -> :telemetry.detach(id) end)
    :ok
  end

  test "selects operationName from the same merged parameters as execution" do
    document = @read <> "\n" <> @write
    params = %{"query" => document, "operationName" => "Read"}

    assert @typename = json_response(request("/graphql?operationName=Write", params), 200)
    assert_received :graphql_execution

    assert_rejected(request("/graphql?operationName=Write", Map.delete(params, "operationName")))
    assert_rejected(request("/graphql?query=#{URI.encode_www_form(@read)}", @write_params))
    assert_rejected(request("/graphql?query=#{URI.encode_www_form(@write)}", %{}))

    assert @typename =
             json_response(
               request("/graphql?query=#{URI.encode_www_form(@write)}", @read_params),
               200
             )
  end

  test "rejects batch wrappers on the ordinary HTTP route before execution" do
    encoded = Jason.encode!([@read_params, @write_params])

    wrappers = [
      [],
      [@read_params],
      [@read_params, @write_params],
      [@read_params, 1],
      %{"_json" => [@read_params]},
      %{"_json" => encoded},
      %{"operations" => [@read_params]},
      %{"operations" => encoded},
      %{"operations" => "{"},
      Map.put(@read_params, "operations", encoded)
    ]

    for params <- wrappers do
      assert_batch_rejected(request("/graphql", params))
    end

    url = "/graphql?_json=#{URI.encode_www_form(encoded)}"
    assert_batch_rejected(request(url, %{}))
    assert_batch_rejected(request(url, @read_params))
  end

  test "rejects batches from anonymous, ordinary bearer and CSRF-verified callers" do
    assert_batch_rejected(
      build_conn()
      |> put_req_header("content-type", "application/json")
      |> post("/graphql", Jason.encode!([@read_params]))
    )

    assert_batch_rejected(
      build_conn()
      |> put_req_header("authorization", "Bearer ordinary")
      |> put_req_header("content-type", "application/json")
      |> post("/graphql", Jason.encode!([@read_params]))
    )

    assert_batch_rejected(
      browser()
      |> put_req_header("origin", "https://ws.groupher.com")
      |> put_req_header("x-groupher-csrf", "1")
      |> put_req_header("content-type", "application/json")
      |> post("/graphql", Jason.encode!([@read_params, @write_params]))
    )
  end

  test "invalid and ambiguous Authorization cannot fall back to a browser cookie" do
    for authorization <- ["Bearer invalid", "Bearer first, Bearer second", "Basic invalid"] do
      conn = browser() |> put_req_header("authorization", authorization)

      assert %{"errors" => [%{"extensions" => %{"code" => _}}]} =
               conn |> post("/graphql", @read_params) |> json_response(401)

      refute_received :graphql_execution
    end

    conn = browser()

    conn = %{
      conn
      | req_headers: [
          {"authorization", "Bearer first"},
          {"authorization", "Bearer second"} | conn.req_headers
        ]
    }

    assert %{"errors" => [_]} = conn |> post("/graphql", @read_params) |> json_response(401)
    refute_received :graphql_execution
  end

  test "raw GraphQL requests use the same document for CSRF and execution" do
    assert @typename = json_response(raw_request(@read), 200)
    assert_received :graphql_execution
    assert_rejected(raw_request(@write))
  end

  test "GET retains the mutation method error and ordinary read support" do
    url = "/graphql?query=#{URI.encode_www_form(@write)}"
    conn = browser() |> get(url)
    assert %{"errors" => [_]} = json_response(conn, 405)
    refute_received :graphql_execution

    read_url = "/graphql?query=#{URI.encode_www_form(@read)}"
    assert @typename = browser() |> get(read_url) |> json_response(200)
    assert_received :graphql_execution
  end

  test "uses the ordinary token limit at the exact boundary, including cookie prechecks" do
    limit = Limits.token_limit(:ordinary)

    query = fn tokens ->
      "query Read { " <> String.duplicate("__typename ", tokens - 4) <> "}"
    end

    for tokens <- [limit - 1, limit] do
      document = query.(tokens)
      assert {:ok, ast_tokens} = Absinthe.Phase.Parse.tokenize(document)
      assert length(ast_tokens) == tokens
      assert @typename = json_response(request("/graphql", %{"query" => document}), 200)
      assert_received :graphql_execution
    end

    assert %{"errors" => [%{"message" => "Token limit exceeded"}]} =
             json_response(request("/graphql", %{"query" => query.(limit + 1)}), 200)

    assert_received :graphql_execution
  end

  test "does not forward GraphQL requests on descendant paths" do
    assert response(request("/graphql/ignored", @read_params), 404)
    refute_received :graphql_execution
  end

  test "ordinary request still returns CORS and no-store headers" do
    conn =
      browser()
      |> put_req_header("origin", "https://ws.groupher.com")
      |> put_req_header("content-type", "application/json")
      |> post("/graphql", Jason.encode!(@read_params))

    assert @typename = json_response(conn, 200)
    assert get_resp_header(conn, "cache-control") == ["no-store"]
    assert get_resp_header(conn, "access-control-allow-origin") == ["https://ws.groupher.com"]
    assert get_resp_header(conn, "access-control-allow-credentials") == ["true"]
  end

  test "retired and long-name hosts do not receive credentialed GraphQL CORS replies" do
    for origin <- ["https://dash.groupher.com", "https://workspace.groupher.com"] do
      conn =
        browser()
        |> put_req_header("origin", origin)
        |> put_req_header("content-type", "application/json")
        |> post("/graphql", Jason.encode!(@read_params))

      assert get_resp_header(conn, "access-control-allow-origin") == []
      assert @typename = json_response(conn, 200)
      assert_received :graphql_execution
    end
  end

  defp assert_batch_rejected(conn) do
    assert %{"errors" => [%{"message" => "GraphQL HTTP batching is not supported."}]} =
             json_response(conn, 400)

    assert get_resp_header(conn, "cache-control") == ["no-store"]
    refute_received :graphql_execution
    refute_received :graphql_request_sql
  end

  defp assert_rejected(conn) do
    assert %{"errors" => [%{"extensions" => %{"code" => "INVALID_CSRF"}}]} =
             json_response(conn, 400)

    assert get_resp_header(conn, "cache-control") == ["no-store"]
    refute_received :graphql_execution
  end

  defp request(url, params) do
    browser()
    |> put_req_header("content-type", "application/json")
    |> post(url, Jason.encode!(params))
  end

  defp raw_request(document) do
    browser()
    |> put_req_header("content-type", "application/graphql")
    |> post("/graphql", document)
  end

  defp browser, do: build_conn() |> Plug.Test.put_req_cookie("groupher-auth.token", "synthetic")

  def observe_pipeline([:absinthe | _], _measurements, _metadata, owner) when owner == self() do
    send(owner, :graphql_execution)
  end

  def observe_pipeline(_event, _measurements, _metadata, owner) when owner == self() do
    send(owner, :graphql_request_sql)
  end

  def observe_pipeline(_event, _measurements, _metadata, _owner), do: :ok
end
