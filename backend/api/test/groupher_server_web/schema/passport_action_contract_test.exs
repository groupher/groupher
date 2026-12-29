defmodule GroupherServerWeb.Schema.PassportActionContractTest do
  use ExUnit.Case, async: true

  alias GroupherServer.Passport
  alias Passport.GateAction, as: Action
  alias GroupherServerWeb.{Middleware, Schema}

  @grant_functions Action.all() |> Enum.map(&String.replace(&1, ".", "_"))

  test "expanded Passport declarations match the reviewed field, thread and grant inventory" do
    rows =
      for root <- [:query, :mutation],
          {name, field} <- Absinthe.Schema.lookup_type(Schema, root).fields,
          {{Middleware.Passport, :call}, opts} <- expanded(field.middleware),
          is_list(opts) do
        assert %{grantable: true, scope: scope} = Action.metadata(opts[:action])
        assert scope in [:global, :community]
        {root, name, opts[:action], opts[:thread]}
      end

    actual = rows |> Enum.sort() |> Enum.map(&inspect/1)
    expected = File.read!(Path.join(__DIR__, "fixtures/passport_fields.txt"))
    assert actual == String.split(expected, "\n", trim: true)
  end

  test "schema declarations, thread mappings and Gate grant expressions use generated constants" do
    files =
      Path.wildcard("lib/groupher_server_web/schema/**/*.ex") ++
        Path.wildcard("lib/groupher_server/cms/gate/access/policy/*.ex") ++
        Path.wildcard("lib/groupher_server/cms/gate/scope/*.ex")

    for file <- files do
      tree = file |> File.read!() |> Code.string_to_quoted!()
      assert violations(tree, file) == [], file
    end
  end

  test "literal and dynamically assembled keys are rejected" do
    for ast <- [
          quote(do: middleware(M.Passport, action: "ticket.create")),
          quote(do: middleware(M.Passport, action: thread <> ".create")),
          quote(unquote: false, do: middleware(M.Passport, action: unquote(grant)))
        ] do
      assert violations(ast, "schema.ex") != []
    end
  end

  test "each open field has one supported community grant" do
    field = Absinthe.Schema.lookup_type(Schema, :query).fields.analysis_trends_overview
    action = Action.analysis_web_read()
    entry = {{Middleware.Passport, :call}, [action: action]}
    assert Schema.PublicContract.action!(:query, field, [entry]) == action

    for invalid <- [
          [],
          [entry, entry],
          [{{Middleware.Passport, :call}, [action: "unknown"]}],
          [{{Middleware.Passport, :call}, [action: Action.community_create()]}]
        ] do
      assert_raise ArgumentError, ~r/query.analysis_trends_overview/, fn ->
        Schema.PublicContract.action!(:query, field, invalid)
      end
    end

    closed = Absinthe.Schema.lookup_type(Schema, :query).fields.ticket_feedback_participants
    assert Schema.PublicContract.action!(:query, closed, [entry]) == nil
  end

  test "expanding an unmapped moderation thread fails during schema construction" do
    require GroupherServerWeb.Schema.Helper.Mutations, warn: false

    for operation <- [
          :article_pin_mutation,
          :article_sink_mutation,
          :article_lock_comment_mutation
        ] do
      ast = {{:., [], [GroupherServerWeb.Schema.Helper.Mutations, operation]}, [], [:undeclared]}
      assert_raise KeyError, fn -> Macro.expand_once(ast, __ENV__) end
    end
  end

  defp expanded([{{Absinthe.Middleware, :shim}, _}] = chain) do
    Absinthe.Middleware.unshim(chain, Schema)
  end

  defp expanded(chain), do: chain

  defp violations(tree, file) do
    thread_file? = String.ends_with?(file, "/schema/helper/mutations.ex")
    gate? = String.contains?(file, "/cms/gate/")

    {_, errors} =
      Macro.prewalk(tree, [], fn
        {:middleware, _, [{:__aliases__, _, [:M, :Passport]}, opts]} = node, acc
        when is_list(opts) ->
          action = Keyword.get(opts, :action)

          valid =
            constant?(action) or (thread_file? and quoted_grant?(action)) or
              (String.ends_with?(file, "/schema/helper/queries.ex") and quoted_grant?(action))

          {node, if(valid, do: acc, else: [action | acc])}

        {:=, _, [{:actions, _, _}, {:%{}, _, pairs}]} = node, acc when thread_file? ->
          valid =
            Enum.all?(pairs, fn {_, {grant, undo}} -> constant?(grant) and constant?(undo) end)

          {node, if(valid, do: acc, else: [node | acc])}

        value, acc when gate? and is_binary(value) ->
          {value,
           if(Regex.match?(~r/^[a-z_]+(?:\.[a-z_]+)+$/, value), do: [value | acc], else: acc)}

        {type, _, [{:passport_action, _, _}, [do: body]]} = node, acc
        when gate? and type in [:def, :defp] ->
          {_, assembled?} =
            Macro.prewalk(body, false, fn
              {op, _, _} = expr, _ when op in [:<>, :<<>>] -> {expr, true}
              expr, found -> {expr, found}
            end)

          {node, if(assembled?, do: [node | acc], else: acc)}

        node, acc ->
          {node, acc}
      end)

    errors
  end

  defp constant?({{:., _, [{:__aliases__, _, [:Action]}, name]}, _, []}) do
    Atom.to_string(name) in @grant_functions
  end

  defp constant?(_), do: false
  defp quoted_grant?({:unquote, _, [{name, _, _}]}), do: name in [:grant, :undo_grant]
  defp quoted_grant?(_), do: false
end
