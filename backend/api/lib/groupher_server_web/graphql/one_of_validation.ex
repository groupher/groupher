defmodule GroupherServerWeb.GraphQL.OneOfValidation do
  @moduledoc """
  校验 OneOf 输入对象恰好提供一个非 null 字段。

  在 Absinthe 原生校验前区分显式 null 和未提供的变量。

      已解析的输入 -> 显式 null 检查 -> 原生 OneOf 校验
  """

  use Absinthe.Phase

  alias Absinthe.Blueprint
  alias Absinthe.Blueprint.Input
  alias Absinthe.Phase.Document.Validation.OneOfDirective
  alias Absinthe.Phase.Error
  alias Absinthe.Type

  @doc "向 Absinthe 文档 pipeline 添加补充校验。"
  def pipeline(pipeline, _options \\ []) do
    Absinthe.Pipeline.insert_before(pipeline, OneOfDirective, __MODULE__)
  end

  @doc "构建包含 OneOf 校验的 HTTP pipeline。"
  def plug_pipeline(config, options) do
    config
    |> Absinthe.Plug.default_pipeline(options)
    |> pipeline()
    |> Absinthe.Pipeline.insert_before(
      Absinthe.Phase.Document.Execution.Resolution,
      GroupherServerWeb.GraphQL.PublicAdmission
    )
    |> Absinthe.Pipeline.insert_after(
      Absinthe.Phase.Document.Result,
      GroupherServerWeb.GraphQL.PublicResult
    )
  end

  @doc false
  def run(blueprint, _options \\ []) do
    {blueprint, _checked} = Blueprint.prewalk(blueprint, %{}, &validate(&1, &2, blueprint))
    {:ok, blueprint}
  end

  defp validate(
         %Input.Object{schema_node: %Type.InputObject{} = type} = node,
         checked,
         _blueprint
       ) do
    if one_of?(type) do
      fields = Enum.reject(node.fields, &is_nil(&1.input_value.normalized))
      node = %{node | fields: fields}

      if mixed_null?(Enum.map(fields, & &1.input_value.normalized)) do
        {put_error(node, error(type.name, node.source_location)), checked}
      else
        {node, checked}
      end
    else
      {node, checked}
    end
  end

  defp validate(
         %Input.Coerced{result: {status, data, lines, errors}, schema_node: %{} = type} = node,
         checked,
         blueprint
       ) do
    key = {node.name, node.definition_location, Type.name(type)}

    {additional, checked} =
      case Map.fetch(checked, key) do
        {:ok, additional} ->
          {additional, checked}

        :error ->
          additional = mixed_null_errors(node.raw, type, blueprint)
          {additional, Map.put(checked, key, additional)}
      end

    {%{node | result: {status, data, lines, Enum.uniq(errors ++ additional)}}, checked}
  end

  defp validate(node, checked, _blueprint), do: {node, checked}

  defp mixed_null_errors(value, %Type.NonNull{of_type: type}, blueprint) do
    mixed_null_errors(value, Type.expand(type, blueprint.schema), blueprint)
  end

  defp mixed_null_errors(%Input.List{items: items}, %Type.List{} = type, blueprint) do
    mixed_null_errors(Enum.map(items, & &1.content), type, blueprint)
  end

  defp mixed_null_errors(value, %Type.List{of_type: type}, blueprint) do
    type = Type.expand(type, blueprint.schema)
    Enum.flat_map(List.wrap(value), &mixed_null_errors(&1, type, blueprint))
  end

  defp mixed_null_errors(%Input.Object{} = object, %Type.InputObject{} = type, blueprint) do
    fields = Enum.map(object.fields, &{&1.name, &1.input_value.content})
    mixed_null_errors(fields, object.source_location, type, blueprint)
  end

  defp mixed_null_errors(map, %Type.InputObject{} = type, blueprint)
       when is_map(map) and not is_struct(map) do
    mixed_null_errors(map, nil, type, blueprint)
  end

  defp mixed_null_errors(_value, _type, _blueprint), do: []

  defp mixed_null_errors(fields, location, type, blueprint) do
    current =
      if one_of?(type) and mixed_null?(Enum.map(fields, &elem(&1, 1))) do
        [{type.name, location}]
      else
        []
      end

    fields_by_name = Map.new(type.fields, fn {_id, field} -> {field.name, field.type} end)

    current ++
      Enum.flat_map(fields, fn {name, value} ->
        internal_name = blueprint.adapter.to_internal_name(name, :field)
        field_type = Map.get(fields_by_name, internal_name)
        mixed_null_errors(value, Type.expand(field_type, blueprint.schema), blueprint)
      end)
  end

  defp one_of?(type), do: Keyword.has_key?(type.__private__, :one_of)

  defp mixed_null?(values) do
    length(values) > 1 and Enum.count(values, &(not null?(&1))) == 1
  end

  defp null?(nil), do: true
  defp null?(%Input.Null{}), do: true
  defp null?(_value), do: false

  defp error(type_name, location) do
    %Error{
      locations: [location],
      message:
        ~s[The Input Type "#{type_name}" has the @oneOf directive. It must have exactly one non-null field.],
      phase: __MODULE__
    }
  end
end
