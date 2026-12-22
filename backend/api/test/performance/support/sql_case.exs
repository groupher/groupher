defmodule GroupherServer.Performance.SqlCase do
  @moduledoc false

  import ExUnit.Assertions
  import Phoenix.ConnTest
  import Plug.Conn
  alias GroupherServer.Performance
  alias Performance.SqlCapture

  @endpoint GroupherServerWeb.Endpoint

  def document(operation) do
    dir = System.fetch_env!("SCENARIO_GRAPHQL_DIR")
    File.read!(Path.join(dir, operation <> ".graphql"))
  end

  def request(conn, operation, variables, opts \\ []) do
    query = Keyword.get_lazy(opts, :document, fn -> document(operation) end)
    request_id = Ecto.UUID.generate()

    {result, sample} =
      SqlCapture.capture(request_id, operation, fn ->
        response =
          conn
          |> put_req_header("x-request-id", request_id)
          |> post("/graphql", %{
            query: query,
            operationName: operation,
            variables: variables
          })

        body = json_response(response, 200)

        if probe = opts[:probe], do: probe.(body)
        body = Map.put(body, :response_bytes, byte_size(response.resp_body))

        case {opts[:expected_error], error_codes(body)} do
          {code, [code]} when is_integer(code) -> {:ok, body}
          _ -> body
        end
      end)

    body =
      case result do
        {:ok, response} -> response
        response -> response
      end

    {:ok, ast} = Absinthe.Phase.Parse.run(query, [])
    fields = field_paths(ast.input.definitions)

    {body["data"],
     Map.merge(sample, %{
       responseBytes: body.response_bytes,
       errorCodes: error_codes(body),
       document: SqlCapture.digest(query),
       fields: fields,
       variables: variable_shape(variables)
     })}
  end

  def publish(key, sample, dimensions, extra_metrics \\ %{}) do
    row =
      Map.merge(sample, %{
        key: key,
        dimensions: dimensions,
        metrics: Map.merge(SqlCapture.counts(sample.queries), extra_metrics),
        fingerprints: SqlCapture.fingerprints(sample.queries)
      })

    path = System.fetch_env!("SCENARIO_SQL_REPORT")
    File.write!(path, Jason.encode!(row) <> "\n", [:append])
    assert sample.status == "collected", "SQL sample #{key}: #{sample.status}"
  end

  defp error_codes(body) do
    Enum.map(body["errors"] || [], &get_in(&1, ["extensions", "code"]))
  end

  defp variable_shape(value) when is_map(value) do
    Map.new(value, fn {key, child} -> {key, variable_shape(child)} end)
  end

  defp variable_shape(value) when is_list(value), do: %{count: length(value)}
  defp variable_shape(value) when is_integer(value), do: "integer"
  defp variable_shape(_value), do: "scalar"

  defp field_paths(nodes, parents \\ []) do
    Enum.flat_map(nodes, fn
      %Absinthe.Language.Field{name: name, selection_set: nil} ->
        [Enum.join(parents ++ [name], ".")]

      %Absinthe.Language.FragmentSpread{name: name} ->
        [Enum.join(parents ++ ["..." <> name], ".")]

      %{selection_set: %{selections: selections}} = node ->
        name = Map.get(node, :name)
        prefix = if name, do: parents ++ [name], else: parents
        field_paths(selections, prefix)

      _ ->
        []
    end)
    |> Enum.sort()
  end
end
