defmodule GroupherServerWeb.GraphQL.PagiCoverage do
  @moduledoc """
  从编译后的 Absinthe Schema 找到分页参数及其复杂度回调。

      编译后的 Schema 类型 -> 分页输入类型 -> Absinthe.Type.function -> PagiCost
  """

  alias Absinthe.{Schema, Type}
  alias GroupherServerWeb.GraphQL.PagiCost

  @pagination_input_types [:pagi_input, :offset_pagi_input]

  @doc "列出使用分页输入类型的字段，附其 Absinthe 成本回调。"
  @spec fields(Schema.t()) :: [{String.t(), term()}]
  def fields(schema) do
    schema.__absinthe_types__(:all)
    |> Map.keys()
    |> Enum.map(&Schema.lookup_type(schema, &1))
    |> Enum.flat_map(fn
      %type{fields: fields, name: name} when type in [Type.Object, Type.Interface] ->
        for {_identifier, field} <- fields,
            Enum.any?(field.args, fn {_identifier, arg} ->
              Type.unwrap(arg.type) in @pagination_input_types
            end) do
          {"#{name}.#{field.name}", Type.function(field, :complexity)}
        end

      _other ->
        []
    end)
    |> Enum.sort_by(&elem(&1, 0))
  end

  @doc "返回缺少标准分页成本回调的字段。"
  @spec missing([{String.t(), term()}]) :: [String.t()]
  def missing(fields) do
    for {field, callback} <- fields, not pagi_cost?(callback), do: field
  end

  defp pagi_cost?(callback) when is_function(callback, 2) do
    callback == (&PagiCost.calculate/2) or
      (Function.info(callback, :type) == {:type, :local} and
         Function.info(callback, :module) == {:module, PagiCost})
  end

  defp pagi_cost?(_callback), do: false
end
