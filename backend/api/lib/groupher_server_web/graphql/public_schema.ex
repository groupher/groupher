defmodule GroupherServerWeb.GraphQL.PublicSchema do
  @moduledoc """
  公开根 -> 可达类型 -> SDL

  使用编译后根字段的授权声明和共享类型的业务投影生成标准 SDL。
  重新计算可达性，保留原始类型、描述、参数、默认值和指令。
  """
  alias Absinthe.{Pipeline, Type}
  alias Absinthe.Phase.Schema, as: Phase
  alias GroupherServerWeb.Schema.PublicContract

  def render(schema) do
    operations =
      PublicContract.operations(schema) |> Map.reject(fn {_, op} -> op.experiment end)

    pipeline =
      schema
      |> Pipeline.for_schema(prototype_schema: schema.__absinthe_prototype_schema__())
      |> Pipeline.upto({Phase.Validation.Result, pass: :final})
      |> Absinthe.Schema.apply_modifiers(schema, [])

    {:ok, blueprint, _} = Pipeline.run(schema.__absinthe_blueprint__(), pipeline)
    [definition] = blueprint.schema_definitions
    roots = MapSet.new(operations, fn {{root, _}, _} -> root end)
    declaration = definition.schema_declaration

    declaration = %{
      declaration
      | field_definitions: Enum.filter(declaration.field_definitions, &(&1.identifier in roots))
    }

    scopes =
      Enum.reduce(operations, %{}, fn {{root, id}, op}, acc ->
        field = Absinthe.Schema.lookup_type(schema, root).fields[id]
        scope = scope(op)
        reach(schema, field.type, scope, acc)
      end)

    types = Enum.map(definition.type_definitions, &project(&1, operations, scopes))
    definition = %{definition | schema_declaration: declaration, type_definitions: types}

    {:ok, projected} =
      Phase.MarkReferenced.run(%{blueprint | schema_definitions: [definition]}, [])

    sdl = Absinthe.Schema.Notation.SDL.Render.inspect(projected, %{pretty: true})
    {:ok, _} = Absinthe.Phase.Parse.run(sdl, [])
    {sdl, metadata(operations, schema, scopes)}
  end

  defp reach(schema, type, scope, acc) do
    type = Absinthe.Schema.lookup_type(schema, type)
    id = type.identifier

    if scope in Map.get(acc, id, []) do
      acc
    else
      acc = Map.update(acc, id, [scope], &[scope | &1])

      case type do
        %Type.Union{types: types} ->
          Enum.reduce(types, acc, &reach(schema, &1, scope, &2))

        %Type.Interface{} ->
          Enum.reduce(
            Absinthe.Schema.implementors(schema, type),
            acc,
            &reach(schema, &1, scope, &2)
          )

        %Type.Object{fields: fields, interfaces: interfaces} ->
          acc = Enum.reduce(interfaces, acc, &reach(schema, &1, scope, &2))

          Enum.reduce(fields, acc, fn {_, field}, acc ->
            if visible?(type, field, scope) and not String.starts_with?(field.name, "__") do
              reach(schema, field.type, scope, acc)
            else
              acc
            end
          end)

        _ ->
          acc
      end
    end
  end

  defp project(type, operations, scopes) do
    type = %{type | __private__: Keyword.delete(type.__private__, :__absinthe_referenced__)}

    case type do
      %{identifier: root, fields: fields} when root in [:query, :mutation, :subscription] ->
        %{type | fields: Enum.filter(fields, &Map.has_key?(operations, {root, &1.identifier}))}

      %{__struct__: module, fields: fields}
      when module in [
             Absinthe.Blueprint.Schema.ObjectTypeDefinition,
             Absinthe.Blueprint.Schema.InterfaceTypeDefinition
           ] ->
        visible = Map.get(scopes, type.identifier, [])

        %{
          type
          | fields:
              Enum.filter(fields, fn field -> Enum.any?(visible, &visible?(type, field, &1)) end)
        }

      _ ->
        type
    end
  end

  def scope(%{effect: :write, action: action}), do: {:command, action}
  def scope(operation), do: operation.visibility

  def visible?(type, field, scope) do
    case Type.meta(field, :visibility) do
      :public -> true
      :read -> scope in [:public, :internal]
      :command -> scope == :internal or match?({:command, _}, scope)
      {:command, action} -> scope == :internal or scope == {:command, action}
      :internal -> scope == :internal
      nil -> Type.meta(type, :restricted) != true
    end
  end

  defp metadata(operations, schema, scopes) do
    operations
    |> Enum.map(fn {{root, id}, operation} ->
      key = String.capitalize(to_string(root)) <> "." <> external(id)
      field = Absinthe.Schema.lookup_type(schema, root).fields[id]
      scope = scope(operation)

      views =
        for {type_id, _} <- reach(schema, field.type, scope, %{}),
            type = Absinthe.Schema.lookup_type(schema, type_id),
            match?(%Type.Object{}, type),
            Type.meta(type, :restricted) == true,
            into: %{} do
          fields =
            for {id, member} <- type.fields, visible?(type, member, scope), do: external(id)

          {type.name, Enum.sort(fields)}
        end

      views =
        Map.filter(views, fn {name, fields} ->
          type = Absinthe.Schema.lookup_type(schema, name)

          Enum.any?(type.fields, fn {id, member} ->
            external(id) not in fields and
              Enum.any?(scopes[type.identifier], &visible?(type, member, &1))
          end)
        end)

      operation = Map.put(operation, :limits, %{})

      operation = %{
        operation
        | locator: Enum.map(operation.locator, &external/1),
          limits:
            external_limits(GroupherServerWeb.GraphQL.PublicInput.sdk_hints(field, operation))
      }

      operation = Map.drop(operation, [:visibility, :experiment])
      operation = if map_size(views) == 0, do: operation, else: Map.put(operation, :views, views)
      {key, ordered(observation(operation, schema, field))}
    end)
    |> Enum.sort()
    |> Jason.OrderedObject.new()
    |> Jason.encode!(pretty: true)
    |> Kernel.<>("\n")
  end

  defp ordered(value) when is_map(value) do
    value
    |> Enum.map(fn {key, item} -> {to_string(key), ordered(item)} end)
    |> Enum.sort()
    |> Jason.OrderedObject.new()
  end

  defp ordered(value) when is_list(value), do: Enum.map(value, &ordered/1)
  defp ordered(value), do: value

  defp observation(operation, schema, field) do
    case Type.meta(field, :observation) do
      nil ->
        operation

      options ->
        summary =
          Map.new(options[:summary], fn
            :days ->
              {:days, [operation.limits["days"]["min"], operation.limits["days"]["max"]]}

            :dimension ->
              type = Absinthe.Schema.lookup_type(schema, field.args.dimension.type)
              {:dimension, type.values |> Map.values() |> Enum.map(& &1.name) |> Enum.sort()}
          end)

        Map.put(operation, :observation, %{summary: summary, feedback: options[:feedback]})
    end
  end

  defp external_limits(value) when is_map(value) do
    Map.new(value, fn {key, item} -> {external(key), external_limits(item)} end)
  end

  defp external_limits(value) when is_list(value), do: Enum.map(value, &external_limits/1)

  defp external_limits(value)
       when is_atom(value) and not is_boolean(value) and not is_nil(value) do
    external(value)
  end

  defp external_limits(value), do: value

  defp external(id) do
    Absinthe.Adapter.LanguageConventions.to_external_name(to_string(id), :field)
  end
end
