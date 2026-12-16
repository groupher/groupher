defmodule GroupherServerWeb.Query.PagiCostTest do
  use ExUnit.Case, async: true

  alias GroupherServer.Pagi
  alias GroupherServerWeb.GraphQL.{ComplexityReplay, PagiCost, PagiCoverage}
  alias GroupherServerWeb.Schema

  defmodule IncompleteSchema do
    use Absinthe.Schema

    input_object :pagi_input do
      field(:offset, :integer)
    end

    input_object :offset_pagi_input do
      field(:size, :integer)
    end

    object :unreferenced do
      field :missing_cost, :integer do
        arg(:pagi, :pagi_input)
      end
    end

    query do
      field :missing_cost, :integer do
        arg(:position, non_null(:pagi_input))
      end

      field :missing_offset_cost, :integer do
        arg(:position, non_null(:offset_pagi_input))
      end

      field :unrelated_cost, :integer do
        arg(:pagi, :pagi_input)
        complexity(42)
      end

      field :wrong_callback, :integer do
        arg(:pagi, :pagi_input)
        complexity(&PagiCost.with_defaults/2)
      end
    end
  end

  test "the compiled schema binds all pagination fields to the common cost" do
    assert [_ | _] = fields = PagiCoverage.fields(Schema)
    assert List.keymember?(fields, "RootQueryType.paged_credentials", 0)
    assert PagiCoverage.missing(fields) == []
  end

  test "coverage detects missing and unrelated callbacks for pagination inputs of any argument name" do
    assert IncompleteSchema
           |> PagiCoverage.fields()
           |> PagiCoverage.missing() ==
             [
               "RootQueryType.missing_cost",
               "RootQueryType.missing_offset_cost",
               "RootQueryType.unrelated_cost",
               "RootQueryType.wrong_callback",
               "Unreferenced.missing_cost"
             ]
  end

  test "explicit Offset and Cursor sizes have the same score including both legal extremes" do
    for size <- [1, 20, Pagi.platform_hard_max()] do
      expected = 1 + size * 5
      assert PagiCost.calculate(%{pagi: %{offset: %{page: 2, size: size}}}, 5) == expected
      assert PagiCost.calculate(%{pagi: %{cursor: %{first: size}}}, 5) == expected
    end
  end

  test "zero-cost selections still pay for each requested entry" do
    for size <- [1, 20, 100] do
      assert PagiCost.calculate(%{pagi: %{offset: %{size: size}}}, 0) == size + 1
      assert PagiCost.calculate(%{pagi: %{cursor: %{first: size}}}, 0) == size + 1
    end

    assert PagiCost.calculate(%{}, 0) == 21
    assert PagiCost.with_defaults(50, 20).(%{pagi: nil}, 0) == 51
    assert PagiCost.with_defaults(50, 20).(%{pagi: %{offset: %{}}}, 0) == 21

    assert {:ok, %{score: 51}} =
             ComplexityReplay.analyze("{ myReports { __typename } }", %{}, nil)
  end

  test "fallback distinguishes no explicit size from invalid explicit sizes" do
    ordinary = 1 + Pagi.platform_default_size() * 5
    conservative = 1 + Pagi.platform_hard_max() * 5

    for args <- [%{}, %{pagi: nil}, %{pagi: %{offset: %{}}}, %{pagi: %{cursor: %{}}}] do
      assert PagiCost.calculate(args, 5) == ordinary
      assert PagiCost.with_defaults(nil, nil).(args, 5) == conservative
    end

    for bad <- [nil, 0, -1, Pagi.platform_hard_max() + 1] do
      assert PagiCost.calculate(%{pagi: %{offset: %{size: bad}}}, 5) == conservative
      assert PagiCost.calculate(%{pagi: %{cursor: %{first: bad}}}, 5) == conservative
    end

    for malformed <- [%{}, %{offset: nil}, %{offset: %{}, cursor: %{}}] do
      assert PagiCost.calculate(%{pagi: malformed}, 5) == conservative
    end
  end

  test "literal and variable values yield the same native PostPage score" do
    literal = "{ postPage(pagi: {offset: {size: 3}}) { entries { id title } } }"
    variable = "query Posts($pagi: PagiInput) { postPage(pagi: $pagi) { entries { id title } } }"

    assert {:ok, %{score: 10}} = ComplexityReplay.analyze(literal, %{}, nil)

    for pagi <- [%{"offset" => %{"size" => 3}}, %{"cursor" => %{"first" => 3}}] do
      assert {:ok, %{score: 10}} = ComplexityReplay.analyze(variable, %{"pagi" => pagi}, "Posts")
    end
  end

  test "AlertWall differentiates an omitted input from an omitted branch size" do
    document = "query Reports($pagi: PagiInput) { myReports(pagi: $pagi) { entries { id } } }"
    reports_default = 1 + GroupherServer.AlertWall.default_page_size() * 2
    branch_default = 1 + Pagi.platform_default_size() * 2

    assert {:ok, %{score: ^reports_default}} = ComplexityReplay.analyze(document, %{}, "Reports")

    assert {:ok, %{score: ^reports_default}} =
             ComplexityReplay.analyze(document, %{"pagi" => nil}, "Reports")

    assert {:ok, %{score: ^branch_default}} =
             ComplexityReplay.analyze(document, %{"pagi" => %{"offset" => %{}}}, "Reports")
  end

  test "compiled Credentials costs follow the direct Offset execution rule" do
    document = """
    query Credentials($pagi: OffsetPagiInput) {
      pagedCredentials(pagi: $pagi) { entries { id } }
    }
    """

    for {input, expected_size} <- [
          {%{}, 20},
          {%{"pagi" => nil}, 20},
          {%{"pagi" => %{}}, 20},
          {%{"pagi" => %{"size" => nil}}, 20},
          {%{"pagi" => %{"size" => -1}}, 1},
          {%{"pagi" => %{"size" => 0}}, 1},
          {%{"pagi" => %{"size" => 1}}, 1},
          {%{"pagi" => %{"size" => 20}}, 20},
          {%{"pagi" => %{"size" => 100}}, 100},
          {%{"pagi" => %{"size" => 101}}, 100}
        ] do
      assert {:ok, %{score: score}} = ComplexityReplay.analyze(document, input, "Credentials")
      assert score == 1 + 2 * expected_size
    end
  end

  test "compiled Credentials charges the page with metadata-only and zero-cost selections" do
    for size <- [1, 20, 100], selection <- ["totalCount", "__typename"] do
      query = "{ pagedCredentials(pagi: {size: #{size}}) { #{selection} } }"
      assert {:ok, %{score: score}} = ComplexityReplay.analyze(query, %{}, nil)
      assert score == 1 + size
    end
  end

  test "compiled native analysis multiplies nested Ticket pagination" do
    document = """
    {
      ticketPageInternal(community: "home", pagi: {offset: {size: 3}}) {
        entries { activity(pagi: {offset: {size: 2}}) { entries { id action } } }
      }
    }
    """

    # Activity: 1 + 2 * (1 + 1 + 1) = 7. Ticket page: 1 + 3 * (1 + 7) = 25.
    assert {:ok, %{score: 25}} = ComplexityReplay.analyze(document, %{}, nil)
  end
end
