defmodule GroupherServerWeb.Schema.PublicContractTest do
  use ExUnit.Case, async: true

  alias GroupherServerWeb.GraphQL.{PublicAdmission, PublicSchema}
  alias GroupherServerWeb.Schema.PublicContract

  defmodule SampleSchema do
    use Absinthe.Schema

    object :sample do
      field(:title, :string)
      field(:count, :integer)
    end

    query do
      field :sample, :sample do
        arg(:community, non_null(:string))
        meta(:public_contract, true)

        meta(:public_access,
          scope: :community,
          action: "analysis.web.read",
          locator: [:community]
        )

        resolve(fn _, _ -> {:ok, %{title: "sample", count: 1}} end)
      end

      field(:private_sample, :string)
    end
  end

  test "one business declaration derives the public interface and grant options" do
    {sdl, json} = PublicSchema.render(SampleSchema)
    assert sdl =~ "sample(community: String!): Sample"
    refute sdl =~ "privateSample"
    assert %{"Query.sample" => %{"action" => "analysis.web.read"}} = Jason.decode!(json)
    assert PublicContract.grant_options(SampleSchema, :api) == []
    assert PublicContract.grant_options(SampleSchema, :mcp) == ["analysis.web.read"]
  end

  test "all ticket commands exclude body text while both read projections retain it" do
    schema = GroupherServerWeb.Schema
    ticket = Absinthe.Schema.lookup_type(schema, :ticket)
    field = ticket.fields.plain_text
    assert PublicSchema.visible?(ticket, field, :public)
    assert PublicSchema.visible?(ticket, field, :community)

    writes =
      PublicContract.operations(schema)
      |> Enum.filter(fn {_, entry} -> entry.effect == :write end)

    assert length(writes) == 16

    for {{:mutation, id}, entry} <- writes do
      root = Absinthe.Schema.lookup_type(schema, :mutation).fields[id]
      assert Absinthe.Schema.lookup_type(schema, root.type) == ticket
      refute PublicSchema.visible?(ticket, field, PublicSchema.scope(entry))
    end
  end

  test "missing, conflicting and unknown actions fail closed" do
    field = Absinthe.Schema.lookup_type(SampleSchema, :query).fields.sample

    assert_raise ArgumentError, fn ->
      PublicContract.declaration!(:query, field, [
        {{GroupherServerWeb.Middleware.Passport, :call}, [action: "analysis.web.read"]}
      ])
    end

    for action <- [nil, "unknown.read"] do
      middleware = [{{GroupherServerWeb.Middleware.Passport, :call}, [action: action]}]

      assert_raise ArgumentError, fn ->
        PublicContract.declaration!(:query, %{field | __private__: []}, middleware)
      end
    end
  end

  test "a non-null field failure cannot erase the committed outcome" do
    alias GroupherServer.CommandPipeline
    alias CommandPipeline.Outcome
    alias GroupherServerWeb.GraphQL.PublicResult

    result = %{data: %{createTicketFromPost: nil}, errors: [%{message: "Non-null field failed"}]}
    blueprint = %{execution: %{context: %{public_operation: %{effect: :write}}}, result: result}

    Outcome.observe(fn ->
      assert {:ok, :committed} = Outcome.record(:committed)

      assert {:ok,
              %{
                result: %{
                  extensions: %{command: :committed},
                  errors: [_],
                  data: %{createTicketFromPost: nil}
                }
              }} =
               PublicResult.run(blueprint, [])
    end)

    assert Outcome.outcome() == nil
  end

  test "scalar restrictions, UTF-8 bytes and nested limits apply before resolution" do
    limits = %{
      input: %{only: [:size, :mode], size: %{only: [1, 2]}, mode: %{only: ["a"]}},
      label: %{max: 3}
    }

    params = %{input: %{size: 1, mode: "a"}, label: "文"}
    assert PublicAdmission.valid_arguments?(params, limits)
    refute PublicAdmission.valid_arguments?(put_in(params.input.size, 3), limits)
    refute PublicAdmission.valid_arguments?(put_in(params.input.mode, "b"), limits)
    refute PublicAdmission.valid_arguments?(put_in(params.label, "文字"), limits)
  end
end
