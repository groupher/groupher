defmodule GroupherServerWeb.GraphQL.ComplexityLimitTest do
  use ExUnit.Case, async: true

  import Phoenix.ConnTest, only: [build_conn: 0, json_response: 2, post: 3]
  import Plug.Test

  @endpoint GroupherServerWeb.Endpoint

  alias GroupherServer.Repo
  alias GroupherServerWeb.GraphQL.{Limits, OneOfValidation}

  defmodule Schema do
    use Absinthe.Schema

    query do
      field :probe, :integer do
        arg(:score, non_null(:integer))
        complexity(fn %{score: score}, _child -> score end)

        resolve(fn _, %{score: score}, %{context: %{caller: caller}} ->
          send(caller, :resolved)
          {:ok, score}
        end)
      end
    end
  end

  test "native complexity admits N-1 and N and skips resolution at N+1" do
    maximum = Limits.max_complexity(:ordinary)

    config =
      Absinthe.Plug.init(
        schema: Schema,
        pipeline: {OneOfValidation, :plug_pipeline},
        context: %{caller: self()},
        analyze_complexity: true,
        max_complexity: maximum
      )

    execute = fn score ->
      conn(:post, "/graphql", %{"query" => "query Boundary { probe(score: #{score}) }"})
      |> Absinthe.Plug.call(config)
      |> then(&Jason.decode!(&1.resp_body))
    end

    for score <- [maximum - 1, maximum] do
      assert %{"data" => %{"probe" => ^score}} = execute.(score)
      assert_received :resolved
    end

    assert %{"errors" => [%{"message" => message} | _]} = execute.(maximum + 1)
    assert message =~ "too complex"
    assert message =~ "maximum is #{maximum}"
    refute_received :resolved
  end

  test "the token check skips the resolver when the document is one token over" do
    maximum = Limits.token_limit(:ordinary)
    query = "query Boundary { probe(score: 1) }"
    {:ok, tokens} = Absinthe.Phase.Parse.tokenize(query)
    padding = String.duplicate(" __typename", maximum - length(tokens))

    config =
      Absinthe.Plug.init(
        schema: Schema,
        context: %{caller: self()},
        token_limit: maximum
      )

    for {suffix, expected} <- [{"}", :ok}, {" __typename}", :rejected}] do
      document = String.trim_trailing(query, "}") <> padding <> suffix
      response = conn(:post, "/graphql", %{"query" => document}) |> Absinthe.Plug.call(config)

      if expected == :ok do
        assert %{"data" => %{"probe" => 1}} = Jason.decode!(response.resp_body)
        assert_received :resolved
      else
        assert %{"errors" => [%{"message" => "Token limit exceeded"}]} =
                 Jason.decode!(response.resp_body)

        refute_received :resolved
      end
    end
  end

  test "the ordinary route rejects an over-budget pagination query before business SQL" do
    maximum = Limits.max_complexity(:ordinary)
    count = div(maximum, 801) + 1

    selections =
      Enum.map_join(1..count, "\n", fn index ->
        ~s[page#{index}: subscribedCommunities(login: "fixture", pagi: $pagi) { ...CostPage }]
      end)

    document = """
    query OverBudget($pagi: PagiInput = {offset: {size: 100}}) {
      #{selections}
    }

    fragment CostPage on CommunityPage {
      entries { slug title desc locale }
      pageInfo { hasNextPage hasPreviousPage }
    }
    """

    id = make_ref()
    event = Repo.config()[:telemetry_prefix] ++ [:query]
    :ok = :telemetry.attach(id, event, &__MODULE__.observe_sql/4, self())
    on_exit(fn -> :telemetry.detach(id) end)

    conn = post(build_conn(), "/graphql", %{"query" => document})
    assert %{"errors" => [%{"message" => message} | _]} = json_response(conn, 200)
    assert message =~ "too complex"
    assert message =~ "maximum is #{maximum}"
    refute_received :graphql_sql
  end

  def observe_sql(_event, _measurements, _metadata, owner) when owner == self() do
    send(owner, :graphql_sql)
  end

  def observe_sql(_event, _measurements, _metadata, _owner), do: :ok
end
