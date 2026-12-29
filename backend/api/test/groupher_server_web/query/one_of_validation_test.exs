defmodule GroupherServerWeb.Query.OneOfValidationTest do
  use ExUnit.Case, async: true

  alias GroupherServerWeb.GraphQL.OneOfValidation

  defmodule Schema do
    use Absinthe.Schema

    input_object :choice do
      directive(:one_of)
      field(:offset, :integer)
      field(:cursor, :integer)
    end

    input_object :wrapper do
      field(:choices, list_of(:choice))
    end

    query do
      field :probe, :string do
        arg(:choice, :choice)
        arg(:wrapper, :wrapper)

        resolve(fn args, %{context: %{recipient: recipient}} ->
          send(recipient, {:probe, args})
          {:ok, "resolved"}
        end)
      end
    end
  end

  test "field variables distinguish omission from explicit null" do
    query = "query Probe($cursor: Int) { probe(choice: {offset: 1, cursor: $cursor}) }"
    assert {:ok, %{data: %{"probe" => "resolved"}}} = run(query)
    assert_received {:probe, %{choice: %{offset: 1}}}

    reject(query, %{"cursor" => nil})
    reject(query, %{"cursor" => 2})
  end

  test "a reusable input variable is validated before any business resolution" do
    query = """
    query Probe($choice: Choice) {
      ...ProbeFields
      repeat: probe(choice: $choice)
    }
    fragment ProbeFields on RootQueryType { probe(choice: $choice) }
    """

    for choice <- [%{"offset" => 3}, %{"cursor" => 3}] do
      assert {:ok, %{data: %{"probe" => "resolved", "repeat" => "resolved"}}} =
               run(query, %{"choice" => choice})

      assert_received {:probe, %{choice: args}}
      assert_received {:probe, %{choice: ^args}}
    end

    for choice <- [
          %{},
          %{"offset" => nil},
          %{"offset" => 3, "cursor" => 3},
          %{"offset" => 3, "cursor" => nil}
        ] do
      reject(query, %{"choice" => choice})
    end
  end

  test "nested non-pagination input objects are validated in literals and variables" do
    reject("{ probe(wrapper: {choices: [{offset: 1, cursor: null}]}) }", %{})

    query = "query Probe($wrapper: Wrapper) { probe(wrapper: $wrapper) }"
    reject(query, %{"wrapper" => %{"choices" => [%{"offset" => 1, "cursor" => nil}]}})

    assert {:ok, %{data: %{"probe" => "resolved"}}} =
             run(query, %{"wrapper" => %{"choices" => [%{"offset" => 1}]}})

    assert_received {:probe, %{wrapper: %{choices: [%{offset: 1}]}}}
  end

  test "an omitted variable cannot satisfy OneOf and an explicit default can" do
    reject("query Probe($offset: Int) { probe(choice: {offset: $offset}) }", %{})

    query = "query Probe($choice: Choice = {offset: 4}) { probe(choice: $choice) }"
    assert {:ok, %{data: %{"probe" => "resolved"}}} = run(query)
    assert_received {:probe, %{choice: %{offset: 4}}}

    reject(
      "query Probe($choice: Choice = {offset: 4, cursor: null}) { probe(choice: $choice) }",
      %{}
    )
  end

  defp reject(query, variables) do
    assert {:ok, %{errors: [%{message: message} = error]}} = run(query, variables)
    assert message =~ ~s[The Input Type "Choice" has the @oneOf directive.]
    refute Map.has_key?(error, :path)
    refute_received {:probe, _}
  end

  defp run(query, variables \\ %{}) do
    Absinthe.run(query, Schema,
      pipeline_modifier: &OneOfValidation.pipeline/2,
      variables: variables,
      context: %{recipient: self()}
    )
  end
end
