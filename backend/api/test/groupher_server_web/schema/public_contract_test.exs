defmodule GroupherServerWeb.Schema.PublicContractTest do
  use ExUnit.Case, async: true

  alias GroupherServerWeb.GraphQL.PublicSchema
  alias GroupherServerWeb.GraphQL.PublicInput
  alias GroupherServerWeb.Schema.PublicContract

  defmodule SampleSchema do
    use Absinthe.Schema
    alias GroupherServerWeb.Middleware, as: M

    object :sample do
      field(:title, :string)
      field(:count, :integer)
    end

    query do
      field :sample, :sample do
        arg(:community, non_null(:string))
        meta(:open, true)

        middleware(M.Passport, action: "analysis.web.read")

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
    assert PublicContract.grant_options(SampleSchema, :api) == ["analysis.web.read"]
    assert PublicContract.grant_options(SampleSchema, :mcp) == ["analysis.web.read"]
  end

  test "内部工单读与 Passport 权限逐根绑定，普通读取不继承内部视图" do
    for {_, op} <- PublicContract.operations(GroupherServerWeb.Schema) do
      assert op.visibility == :internal ==
               (op.action == GroupherServer.Passport.GateAction.ticket_read_internal())
    end
  end

  test "all ticket commands exclude body text while both read projections retain it" do
    schema = GroupherServerWeb.Schema
    ticket = Absinthe.Schema.lookup_type(schema, :ticket)
    field = ticket.fields.plain_text
    assert PublicSchema.visible?(ticket, field, :public)
    assert PublicSchema.visible?(ticket, field, :internal)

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
      PublicContract.declaration!(
        :query,
        field,
        [
          {{GroupherServerWeb.Middleware.Passport, :call}, [action: "analysis.web.read"]},
          {{GroupherServerWeb.Middleware.Passport, :call}, [action: "analysis.web.read"]}
        ]
      )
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

    blueprint = %{
      execution: %{context: %{public_operations: %{"ticket" => %{effect: :write}}}},
      result: result
    }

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

  test "UUID 参数拒绝旧 ID 变量和非法字面量，保留社区内编号" do
    schema = GroupherServerWeb.Schema
    id = Ecto.UUID.generate()
    query = "query($id: ID!) { ticketInternal(community: \"home\", id: $id) { id } }"

    assert {:ok, %{errors: [%{message: error} | _]}} =
             Absinthe.run(query, schema, variables: %{"id" => id})

    assert error =~ "UUID"

    for query <- [
          String.replace(query, "ID!", "UUID!"),
          "{ ticketInternal(community: \"home\", id: \"invalid\") { id } }"
        ] do
      assert {:ok, %{errors: [_ | _]}} =
               Absinthe.run(query, schema, variables: %{"id" => "invalid"})
    end

    assert Absinthe.Schema.lookup_type(schema, :query).fields.ticket.args.inner_id.type.of_type ==
             :integer
  end

  test "建单限制按 UTF-8 字节与直接业务校验一致" do
    alias GroupherServer.CMS
    alias CMS.Tickets

    field =
      Absinthe.Schema.lookup_type(GroupherServerWeb.Schema, :mutation).fields.create_ticket_from_post

    entry =
      PublicContract.operations(GroupherServerWeb.Schema)[{:mutation, :create_ticket_from_post}]

    for {key, max} <- [title: 200, digest: 2000], size <- [max - 1, max, max + 1] do
      value = String.duplicate("文", div(size, 3)) <> String.duplicate("a", rem(size, 3))
      input = %{key => value}
      assert PublicInput.valid?(field, input, entry) == size <= max
      assert match?({:ok, _}, Tickets.validate_creation(input)) == size <= max
    end
  end

  test "分页、嵌套过滤与 UTF-8 字节限制按输入类型检查" do
    schema = GroupherServerWeb.Schema
    field = Absinthe.Schema.lookup_type(schema, :query).fields.post_page
    entry = PublicContract.operations(schema)[{:query, :post_page}]

    args = %{
      thread: :post,
      filter: %{community: "home", community_tag: String.duplicate("文", 33)},
      pagi: %{offset: %{size: 20}}
    }

    assert PublicInput.valid?(field, args, entry)
    refute PublicInput.valid?(field, put_in(args.pagi.offset.size, 21), entry)

    refute PublicInput.valid?(
             field,
             put_in(args.pagi, %{offset: %{size: 20}, cursor: %{first: 20}}),
             entry
           )

    refute PublicInput.valid?(field, Map.delete(args, :filter), entry)
    refute PublicInput.valid?(field, put_in(args.filter.community_tag, nil), entry)

    refute PublicInput.valid?(
             field,
             put_in(args.filter.community_tag, String.duplicate("文", 34)),
             entry
           )

    refute PublicInput.valid?(
             field,
             put_in(args.filter, Map.put(args.filter, :draft, true)),
             entry
           )
  end

  test "窗口和来源边界按实际参数类型执行，拒绝空值和替代来源" do
    schema = GroupherServerWeb.Schema
    operations = PublicContract.operations(schema)
    now = ~U[2026-01-01 00:00:00Z]

    for {name, first, last, days} <- [
          {:ticket_timeline, :window_start, :window_end, 90},
          {:community_logs_summary, :from, :until, 30},
          {:community_mcp_summary, :from, :until, 30},
          {:community_api_summary, :from, :until, 30}
        ] do
      field = Absinthe.Schema.lookup_type(schema, :query).fields[name]
      entry = operations[{:query, name}]
      limit = DateTime.add(now, days, :day)
      assert PublicInput.valid?(field, %{first => now, last => limit}, entry)

      for stop <- [now, DateTime.add(now, -1), DateTime.add(limit, 1, :microsecond)] do
        refute PublicInput.valid?(field, %{first => now, last => stop}, entry)
      end
    end

    mutation = Absinthe.Schema.lookup_type(schema, :mutation)
    link = mutation.fields.link_ticket_source
    entry = operations[{:mutation, :link_ticket_source}]
    source = %{parent_thread: :post, parent_number: 1}
    assert PublicInput.valid?(link, %{source_path: source}, entry)

    for invalid <- [nil, %{parent_number: 0}, Map.put(source, :comment_number, nil)] do
      refute PublicInput.valid?(link, %{source_path: invalid}, entry)
    end

    refute PublicInput.valid?(link, %{}, entry)
    refute PublicInput.valid?(link, %{source_path: source, source_id: "1"}, entry)

    update = mutation.fields.add_ticket_update
    entry = operations[{:mutation, :add_ticket_update}]
    assert PublicInput.valid?(update, %{visibility: :internal, body: "进度"}, entry)
    refute PublicInput.valid?(update, %{visibility: :public, body: "进度"}, entry)

    refute PublicInput.valid?(
             update,
             %{visibility: :internal, expected_lifecycle_version: 1},
             entry
           )
  end
end
