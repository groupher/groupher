defmodule GroupherServerWeb.GraphQL.ComplexityReplayTest do
  use ExUnit.Case, async: true

  alias GroupherServerWeb.GraphQL.ComplexityReplay

  defmodule Schema do
    use Absinthe.Schema

    query do
      field :first_field, :integer do
        complexity(2)
        resolve(fn _, _ -> raise "offline analysis must not resolve fields" end)
      end

      field :would_resolve, :integer do
        complexity(7)
        resolve(fn _, _ -> raise "offline analysis must not resolve fields" end)
      end
    end
  end

  test "returns the native score for the selected operation without execution" do
    document = "query First { firstField } query Second { wouldResolve }"

    assert {:ok, %{score: 2, tokens: tokens}} =
             ComplexityReplay.analyze(document, %{}, "First", Schema)

    assert {:ok, %{score: 7, tokens: ^tokens}} =
             ComplexityReplay.analyze(document, %{}, "Second", Schema)
  end

  test "distinguishes the native complexity rejection from validation errors" do
    document = "query Limited { wouldResolve }"

    assert {:ok, %{score: 7, rejection: nil}} =
             ComplexityReplay.analyze(document, %{}, "Limited", Schema, 7)

    assert {:ok, %{score: 7, rejection: :complexity}} =
             ComplexityReplay.analyze(document, %{}, "Limited", Schema, 6)

    assert {:error, [_ | _]} =
             ComplexityReplay.analyze("query Limited { unknown }", %{}, "Limited", Schema, 6)
  end

  test "reports parser, operation selection and validation errors without treating them as scores" do
    assert {:error, [_ | _]} = ComplexityReplay.analyze("query {", %{}, nil, Schema)

    assert {:error, [_ | _]} =
             ComplexityReplay.analyze(
               "query First { firstField } query Second { wouldResolve }",
               %{},
               nil,
               Schema
             )

    assert {:error, [_ | _]} =
             ComplexityReplay.analyze("query { unknown }", %{}, nil, Schema)
  end

  test "shares HTTP OneOf validation for resolved variables" do
    document = """
    query Replay($pagi: PagiInput) {
      pagedUsers(pagi: $pagi) { entries { login } }
    }
    """

    assert {:ok, %{score: _}} =
             ComplexityReplay.analyze(document, %{"pagi" => %{"offset" => %{}}}, "Replay")

    assert {:error, [message]} =
             ComplexityReplay.analyze(
               document,
               %{"pagi" => %{"offset" => %{}, "cursor" => nil}},
               "Replay"
             )

    assert message =~ "exactly one"
  end
end
