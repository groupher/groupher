defmodule Mix.Tasks.Graphql.Complexity do
  @shortdoc "回放普通、API 和 MCP 的原生 GraphQL 复杂度"
  @moduledoc """
  从标准输入读取普通入口操作样本，附加 API 开放字段与 MCP 固定操作。
  报告采用 JSON Lines，运行同一分析器的 --check 模式会拒绝超限样本。

      操作清单 -> 原生 pipeline 回放 -> JSON Lines 报告与 CI 退出状态
  """

  use Mix.Task

  alias Absinthe.Language.{Document, Field, OperationDefinition}
  alias Absinthe.Phase.Parse
  alias GroupherServerWeb.GraphQL.ComplexityReplay
  alias GroupherServerWeb.GraphQL.Limits
  alias GroupherServerWeb.McpGraphql.Operation
  alias GroupherServerWeb.Schema

  @requirements ["compile", "app.config"]

  @impl Mix.Task
  def run(args) when args in [[], ["--check"]] do
    {:ok, _} = Application.ensure_all_started(:absinthe)
    {:ok, _} = Application.ensure_all_started(:jason)

    ordinary = :stdio |> IO.read(:eof) |> Jason.decode!()
    validate_inventory!(ordinary)
    rows = Enum.map(ordinary ++ credential_samples(ordinary), &analyze/1)

    Enum.each(rows, &emit/1)
    emit(summary(rows))

    if Enum.any?(rows, &failed?(&1, args)) do
      Mix.raise("GraphQL 回放失败")
    end
  end

  def run(_args), do: Mix.raise("用法: mix graphql.complexity [--check]")

  defp credential_samples(ordinary) do
    source = "backend/api/lib/groupher_server_web/mcp_graphql/operation.ex"

    mcp =
      for name <- Enum.sort(Operation.names()) do
        variables =
          case name do
            "CurrentUser" -> %{}
            "McpAnalysisTrendPages" -> %{"community" => "home", "dimension" => "PATH"}
            "McpAnalysisTrendSources" -> %{"community" => "home", "dimension" => "CHANNEL"}
            _overview_or_traffic -> %{"community" => "home"}
          end

        params = %{"query" => Operation.document(name), "variables" => variables}
        authorization = %{grants: [%{community: %{slug: "home"}}]}
        {:ok, ^name} = Operation.validate(params, authorization)
        sample("mcp", source, name, params["query"], variables)
      end

    api_name = "McpAnalysisTrendsOverview"
    api = sample("api", source, api_name, Operation.document(api_name), %{"community" => "home"})

    dashboard_api =
      Enum.find(ordinary, &(&1["name"] == "AnalysisTrendsOverview")) ||
        Mix.raise("缺少 API 开放字段的 Dashboard 选择集")

    dashboard_api = %{dashboard_api | "entry" => "api", "kind" => "credential"}
    validate_api_roots!([api, dashboard_api])
    [api, dashboard_api | mcp]
  end

  defp validate_api_roots!(samples) do
    exposed =
      for root <- [:query, :mutation],
          {_identifier, field} <- Absinthe.Schema.lookup_type(Schema, root).fields,
          Absinthe.Type.meta(field, :api) == true,
          into: MapSet.new() do
        {root, Absinthe.Adapter.LanguageConventions.to_external_name(field.name, :field)}
      end

    covered =
      for %{"document" => document} <- samples,
          {:ok, %{input: %Document{definitions: definitions}}} = Parse.run(document, []),
          %OperationDefinition{operation: root, selection_set: %{selections: selections}} <-
            definitions,
          %Field{name: field} <- selections,
          into: MapSet.new() do
        {root, field}
      end

    if covered != exposed do
      Mix.raise("API 开放字段覆盖差异: #{inspect(MapSet.difference(exposed, covered))}")
    end
  end

  defp sample(entry, source, name, document, variables) do
    %{
      "entry" => entry,
      "source" => source,
      "kind" => "credential",
      "name" => name,
      "document" => document,
      "variables" => variables,
      "scenario" => "default"
    }
  end

  defp validate_inventory!(samples) do
    kinds = MapSet.new(samples, &Map.fetch!(&1, "kind"))
    required = MapSet.new(~w[generated internal ssr fixture ide])
    missing = MapSet.difference(required, kinds)

    unless MapSet.size(missing) == 0 do
      Mix.raise("缺少必测样本类别: #{Enum.join(Enum.sort(missing), ", ")}")
    end
  end

  defp analyze(%{"name" => name, "document" => document, "variables" => variables} = sample) do
    row = Map.drop(sample, ["document", "variables"])
    entry = Map.fetch!(%{"ordinary" => :ordinary, "api" => :api, "mcp" => :mcp}, sample["entry"])
    limit = Limits.max_complexity(entry)

    case ComplexityReplay.analyze(document, variables, name) do
      {:ok, %{score: score, tokens: tokens} = result} ->
        token_limit = if entry == :ordinary, do: Limits.token_limit(:ordinary), else: :infinity

        Map.merge(
          row,
          Map.merge(result, %{
            limit: limit,
            over_limit: score > limit,
            token_limit: token_limit,
            over_token_limit: tokens > token_limit
          })
        )

      {:error, reasons} ->
        Map.put(row, :errors, Enum.map(reasons, &format_error/1))
    end
  end

  defp format_error(reason) when is_binary(reason), do: reason
  defp format_error(reason), do: inspect(reason)

  defp failed?(%{errors: _}, _args), do: true
  defp failed?(%{over_limit: true}, ["--check"]), do: true
  defp failed?(%{over_token_limit: true}, ["--check"]), do: true
  defp failed?(_row, _args), do: false

  defp summary(rows) do
    stats =
      rows
      |> Enum.group_by(& &1["entry"])
      |> Map.new(fn {entry, entries} ->
        valid = Enum.filter(entries, &Map.has_key?(&1, :score))

        {entry,
         %{
           operations: entries |> Enum.uniq_by(& &1["name"]) |> length(),
           scenarios: length(entries),
           failures: length(entries) - length(valid),
           highest_score: Enum.max_by(valid, & &1.score, fn -> nil end),
           highest_tokens: Enum.max_by(valid, & &1.tokens, fn -> nil end)
         }}
      end)

    %{summary: stats, absinthe: to_string(Application.spec(:absinthe, :vsn))}
  end

  defp emit(data), do: data |> Jason.encode!() |> IO.puts()
end
