defmodule GroupherServerWeb.McpOperationTest do
  use ExUnit.Case, async: true

  alias GroupherServerWeb.McpGraphql.Operation

  @authorization %{grants: [%{community: %{slug: "acme"}}]}

  @pages_document """
  query McpAnalysisTrendPages($community: String!, $days: Int, $dimension: AnalysisTrendPagesDimension!) {
    analysisTrendPages(community: $community, days: $days, dimension: $dimension) {
      status
      items {
        value
        label
        metrics {
          visitors
          visits
          views
          bounceRate
          visitDuration
        }
      }
      error {
        code
        message
        section
        providerStatus
      }
    }
  }
  """

  test "accepts the fixed pages operation with a valid dimension" do
    params = %{
      "query" => @pages_document,
      "variables" => %{"community" => "acme", "dimension" => "PATH"}
    }

    assert {:ok, "McpAnalysisTrendPages"} = Operation.validate(params, @authorization)
  end

  test "days is optional and explicit values must be within the reporting window" do
    validate = fn days ->
      Operation.validate(
        %{
          "query" => @pages_document,
          "variables" => %{"community" => "acme", "dimension" => "PATH", "days" => days}
        },
        @authorization
      )
    end

    for days <- [1, 90], do: assert({:ok, _} = validate.(days))
    for days <- [nil, 0, -1, 91, 365, 1.5], do: assert({:error, :malformed} = validate.(days))
  end

  test "rejects an unknown dimension" do
    params = %{
      "query" => @pages_document,
      "variables" => %{"community" => "acme", "dimension" => "NOPE"}
    }

    assert {:error, :malformed} = Operation.validate(params, @authorization)
  end

  test "rejects extra variables" do
    params = %{
      "query" => @pages_document,
      "variables" => %{"community" => "acme", "dimension" => "PATH", "days" => 7, "extra" => true}
    }

    assert {:error, :malformed} = Operation.validate(params, @authorization)
  end

  test "rejects a community mismatch" do
    params = %{
      "query" => @pages_document,
      "variables" => %{"community" => "other", "dimension" => "PATH"}
    }

    assert {:error, {:community_mismatch, "analysis.web.read"}} =
             Operation.validate(params, @authorization)
  end
end
