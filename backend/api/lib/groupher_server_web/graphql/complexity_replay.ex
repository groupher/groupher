defmodule GroupherServerWeb.GraphQL.ComplexityReplay do
  @moduledoc """
  离线复用 HTTP 文档 pipeline，执行复杂度分析和错误格式化阶段。
  不调用 Resolution、授权 middleware 或任何业务 Resolver。

      操作文档与变量 -> HTTP 校验阶段 -> Absinthe 原生复杂度 -> 计分报告
  """

  alias Absinthe.{Blueprint, Pipeline}
  alias Absinthe.Phase.Document
  alias Absinthe.Phase.Parse
  alias GroupherServerWeb.GraphQL.OneOfValidation
  alias GroupherServerWeb.Schema

  @doc "返回所选操作的原生复杂度及离线 Lexer 的 Token 数。"
  def analyze(document, variables, operation_name, schema \\ Schema, limit \\ :infinity) do
    options = [
      analyze_complexity: true,
      max_complexity: limit,
      operation_name: operation_name,
      variables: variables
    ]

    pipeline =
      %{schema_mod: schema, conn_private: %{http_method: "POST"}}
      |> OneOfValidation.plug_pipeline(options)
      |> Pipeline.upto(Document.Complexity.Result)
      |> Kernel.++([Document.Result])

    case Pipeline.run(document, pipeline) do
      {:ok, blueprint, phases} ->
        score(blueprint, document, phases)

      {:error, reason, _phases} ->
        {:error, List.wrap(reason)}
    end
  end

  defp score(blueprint, document, phases) do
    with {:ok, rejection} <- classify(blueprint.execution.validation_errors),
         true <- Document.Complexity.Result in phases,
         %{complexity: complexity} when is_integer(complexity) <-
           Blueprint.current_operation(blueprint),
         {:ok, tokens} <- Parse.tokenize(document) do
      {:ok, %{score: complexity, tokens: length(tokens), rejection: rejection}}
    else
      {:error, _} = error -> error
      _ -> {:error, ["所选操作未返回复杂度"]}
    end
  end

  defp classify([]), do: {:ok, nil}

  defp classify(errors) do
    if Enum.all?(errors, &(&1.phase == Document.Complexity.Result)) do
      {:ok, :complexity}
    else
      {:error, Enum.map(errors, & &1.message)}
    end
  end
end
