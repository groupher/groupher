defmodule GroupherServerWeb.GraphQL.PublicAdmission do
  @moduledoc """
  校验 -> 授权 -> 执行

  在 Absinthe 原生校验和复杂度分析之后、执行之前检查实际根字段、参数及关联选集。
  具名片段只检查一次。即使条件指令跳过字段，也不能携带禁止的选集。
  """
  use Absinthe.Phase
  alias Absinthe.Blueprint.Document.{Field, Fragment}
  alias GroupherServerWeb.{GraphQL.PublicSchema, Schema.PublicContract}

  def run(%{execution: %{context: %{actor: %{credential: credential}}}} = bp, _)
      when not is_nil(credential) do
    check(bp, credential)
  end

  def run(bp, _), do: {:ok, bp}

  defp check(%{operations: [%{type: :query} = operation]} = bp, %{mode: :api} = credential) do
    entries = entries(bp.schema, :query)

    approved =
      Map.filter(entries, fn {_, entry} ->
        PublicContract.admitted?(entry, :api, credential.type)
      end)

    root_fragments = Enum.filter(bp.fragments, &(&1.schema_node.identifier == :query))
    root_fields = [operation | root_fragments]
    nested = %{bp | fragments: bp.fragments -- root_fragments}

    if Enum.all?(root_fields, &valid_api_fields?(&1.selections, approved, nested)) do
      {:ok, put_in(bp.execution.context[:public_operations], approved)}
    else
      reject(bp)
    end
  end

  defp check(bp, credential) do
    with [operation] <- bp.operations,
         [%Field{schema_node: %{identifier: id}} = field] <- operation.selections,
         %{^id => entry} <- entries(bp.schema, operation.type),
         true <- PublicContract.admitted?(entry, credential.mode, credential.type),
         true <- valid_field?(bp, field, entry) do
      context = Map.put(bp.execution.context, :public_operation, entry)
      context = if entry.scope == :public, do: Map.delete(context, :cur_user), else: context
      {:ok, put_in(bp.execution.context, context)}
    else
      _ -> reject(bp)
    end
  end

  defp valid_api_fields?(selections, approved, bp) do
    Enum.all?(selections, fn
      %Fragment.Spread{} ->
        true

      %Fragment.Inline{selections: fields} ->
        valid_api_fields?(fields, approved, bp)

      %Field{schema_node: %{identifier: id}} when id in [:__type, :__schema, :__typename] ->
        false

      %Field{schema_node: %{identifier: id}} = field ->
        case approved[id] do
          nil -> true
          entry -> valid_field?(bp, field, entry)
        end

      _ ->
        false
    end)
  end

  defp valid_field?(bp, field, entry) do
    scope = PublicSchema.scope(entry)

    (entry.scope == :identity or is_binary(get_in(field.argument_data, entry.locator))) and
      valid_arguments?(field.argument_data, entry.limits) and visible?(bp, field, scope)
  end

  defp entries(schema, type) do
    for {{^type, id}, entry} <- PublicContract.operations(schema), into: %{}, do: {id, entry}
  end

  defp reject(bp) do
    error = %Absinthe.Phase.Error{
      phase: __MODULE__,
      message: "Operation or selection outside the public contract",
      extra: %{code: "PUBLIC_CONTRACT_DENIED"}
    }

    bp = put_in(bp.execution.validation_errors, [error])

    result =
      if match?([%{type: :mutation}], bp.operations),
        do: %{extensions: %{command: "rejected"}},
        else: %{}

    {:jump, %{bp | result: result}, Absinthe.Phase.Document.Result}
  end

  defp visible?(bp, field, scope) do
    parent = Absinthe.Schema.lookup_type(bp.schema, field.schema_node.type)

    allowed?(field.selections, parent, bp.schema, scope) and
      Enum.all?(bp.fragments, &allowed?(&1.selections, &1.schema_node, bp.schema, scope))
  end

  defp allowed?(fields, parent, schema, scope) do
    Enum.all?(fields, fn
      %Fragment.Spread{} ->
        true

      %Fragment.Inline{} = fragment ->
        allowed?(fragment.selections, fragment.schema_node || parent, schema, scope)

      %Field{schema_node: %{identifier: :__typename}} ->
        true

      %Field{schema_node: %{identifier: id, type: type}, selections: selections} ->
        Map.has_key?(parent.fields, id) and
          PublicSchema.visible?(parent, parent.fields[id], scope) and
          allowed?(selections, Absinthe.Schema.lookup_type(schema, type), schema, scope)

      _ ->
        false
    end)
  end

  def valid_arguments?(args, limits) do
    valid_rules?(args, limits) and
      Enum.all?(Map.drop(limits, [:window, :any, :required, :nullable, :forbidden]), fn {key,
                                                                                         rule} ->
        case Map.fetch(args, key) do
          :error -> not Map.get(rule, :required, false)
          {:ok, value} -> rule[:forbidden] != true and valid?(value, rule)
        end
      end)
  end

  defp valid_rules?(args, %{any: keys}), do: Enum.any?(keys, &Map.has_key?(args, &1))

  defp valid_rules?(args, %{window: %{start: start, stop: stop, days: days}}) do
    case {args[start], args[stop]} do
      {%DateTime{} = first, %DateTime{} = last} ->
        DateTime.diff(last, first, :microsecond) in 1..(days * 86_400_000_000)

      _ ->
        false
    end
  end

  defp valid_rules?(_, _), do: true

  defp valid?(nil, rule), do: rule[:nullable] == true

  defp valid?(value, %{only: allowed} = rule) when is_map(value) do
    Enum.all?(Map.keys(value), &(&1 in allowed)) and
      valid_arguments?(value, Map.delete(rule, :only))
  end

  defp valid?(value, %{only: allowed}), do: value in allowed

  defp valid?(value, %{local_id: true}) do
    is_binary(value) and Regex.match?(~r/^[1-9][0-9]{0,9}$/, value)
  end

  defp valid?(value, %{uuid: true}) do
    is_binary(value) and match?({:ok, _}, Ecto.UUID.cast(value))
  end

  defp valid?(value, rule) when is_map(value), do: valid_arguments?(value, rule)

  defp valid?(value, rule) when is_list(value) do
    bounded?(length(value), rule) and Enum.all?(value, &valid?(&1, rule[:item] || %{}))
  end

  defp valid?(value, rule) when is_binary(value) do
    bounded?(byte_size(value), rule) and (rule[:nonblank] != true or String.trim(value) != "")
  end

  defp valid?(value, rule) when is_integer(value), do: bounded?(value, rule)
  defp valid?(_, _), do: true

  defp bounded?(value, rule) do
    value >= Map.get(rule, :min, value) and value <= Map.get(rule, :max, value)
  end
end
