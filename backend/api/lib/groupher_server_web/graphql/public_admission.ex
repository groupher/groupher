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

  @doc "按响应路径定位本次实际执行的根，列表索引不参与查找。"
  def operation(%{context: %{public_operations: operations}} = resolution) do
    case Absinthe.Resolution.path(resolution) do
      [key | _] -> operations[key]
      _ -> nil
    end
  end

  def operation(_), do: nil

  @doc "公开根及其子树只使用公开查看范围，其他根保留自己的身份。"
  def viewer(%{context: %{public_operations: _}} = resolution) do
    case operation(resolution) do
      %{effect: :read, visibility: :public} -> nil
      nil -> nil
      _ -> resolution.context[:cur_user]
    end
  end

  def viewer(%{context: context}), do: context[:cur_user]

  def public_read?(resolution) do
    match?(%{effect: :read, visibility: :public}, operation(resolution))
  end

  defp check(bp, credential) do
    operation = Absinthe.Blueprint.current_operation(bp)
    entries = entries(bp.schema, operation.type)
    fragments = Map.new(bp.fragments, &{&1.name, &1})

    {checked, _} =
      roots(operation.selections, fragments, %{}, MapSet.new(), fn field ->
        entry = entries[field.schema_node.identifier]

        if entry && PublicContract.admitted?(entry, credential.mode, credential.type) &&
             valid_field?(bp, field, entry, fragments) do
          entry
        end
      end)

    {active, _} =
      Absinthe.Resolution.Projector.project(
        operation.selections,
        operation.schema_node,
        [operation],
        %{},
        %{bp.execution | fragments: fragments, schema: bp.schema}
      )

    operations =
      Map.new(active, fn field ->
        key = field.alias || field.name
        {key, checked[key]}
      end)

    cond do
      credential.mode == :api and operation.type == :query ->
        {:ok, put_in(bp.execution.context[:public_operations], operations)}

      map_size(operations) == 1 and Enum.all?(checked, fn {_, entry} -> entry != nil end) ->
        context = Map.put(bp.execution.context, :public_operations, operations)
        {:ok, put_in(bp.execution.context, context)}

      true ->
        reject(bp)
    end
  end

  # 静态检查先于条件指令。重复响应键的任一选集失败即拒绝整个根。
  defp roots(fields, fragments, entries, seen, check) do
    Enum.reduce(fields, {entries, seen}, fn
      %Field{} = field, {entries, seen} ->
        key = field.alias || field.name
        {Map.update(entries, key, check.(field), fn prior -> prior && check.(field) end), seen}

      %Fragment.Inline{selections: nested}, {entries, seen} ->
        roots(nested, fragments, entries, seen, check)

      %Fragment.Spread{name: name}, {entries, seen} ->
        if MapSet.member?(seen, name) do
          {entries, seen}
        else
          roots(fragments[name].selections, fragments, entries, MapSet.put(seen, name), check)
        end
    end)
  end

  defp valid_field?(bp, field, entry, fragments) do
    scope = PublicSchema.scope(entry)
    parent = Absinthe.Schema.lookup_type(bp.schema, field.schema_node.type)

    (entry.scope == :identity or is_binary(get_in(field.argument_data, entry.locator))) and
      GroupherServerWeb.GraphQL.PublicInput.valid?(field.schema_node, field.argument_data, entry) and
      allowed?(field.selections, parent, bp.schema, scope, fragments, MapSet.new()) != :denied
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
      if Absinthe.Blueprint.current_operation(bp).type == :mutation,
        do: %{extensions: %{command: "rejected"}},
        else: %{}

    {:jump, %{bp | result: result}, Absinthe.Phase.Document.Result}
  end

  defp allowed?(fields, parent, schema, scope, fragments, seen) do
    Enum.reduce_while(fields, seen, fn field, seen ->
      result =
        case field do
          %Fragment.Spread{name: name} ->
            fragment = fragments[name]

            if MapSet.member?(seen, name) do
              seen
            else
              allowed?(
                fragment.selections,
                fragment.schema_node,
                schema,
                scope,
                fragments,
                MapSet.put(seen, name)
              )
            end

          %Fragment.Inline{} = fragment ->
            allowed?(
              fragment.selections,
              fragment.schema_node || parent,
              schema,
              scope,
              fragments,
              seen
            )

          %Field{schema_node: %{identifier: :__typename}} ->
            seen

          %Field{schema_node: %{identifier: id, type: type}, selections: selections} ->
            if Map.has_key?(parent.fields, id) and
                 PublicSchema.visible?(parent, parent.fields[id], scope) do
              allowed?(
                selections,
                Absinthe.Schema.lookup_type(schema, type),
                schema,
                scope,
                fragments,
                seen
              )
            else
              :denied
            end

          _ ->
            :denied
        end

      if result == :denied, do: {:halt, :denied}, else: {:cont, result}
    end)
  end
end
