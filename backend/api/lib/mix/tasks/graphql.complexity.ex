defmodule Mix.Tasks.Graphql.Complexity do
  @shortdoc "回放普通、API 和 MCP 的原生 GraphQL 复杂度"
  @moduledoc """
  从标准输入读取普通入口操作样本，附加 API 开放字段与 MCP 固定操作。
  报告采用 JSON Lines，运行同一分析器的 --check 模式会校验样本声明的正常通过或原生复杂度拒绝。

      操作清单 -> 原生 pipeline 回放 -> JSON Lines 报告与 CI 退出状态
  """

  use Mix.Task

  alias Absinthe.Language.{Document, Field, OperationDefinition}
  alias Absinthe.Phase.Parse
  alias GroupherServer.Pagi
  alias GroupherServerWeb.GraphQL.ComplexityReplay
  alias GroupherServerWeb.GraphQL.Limits
  alias GroupherServerWeb.Schema

  @requirements ["compile", "app.config"]
  @fixtures Path.expand("../../../../../contracts/graphql/fixtures", __DIR__)

  @impl Mix.Task
  def run(args) when args in [[], ["--check"]] do
    {:ok, _} = Application.ensure_all_started(:absinthe)
    {:ok, _} = Application.ensure_all_started(:jason)

    ordinary = :stdio |> IO.read(:eof) |> Jason.decode!()
    validate_inventory!(ordinary)
    validate_pagination_samples!(ordinary)
    rows = Enum.map(ordinary ++ credential_samples(ordinary), &analyze/1)

    Enum.each(rows, &emit/1)
    emit(summary(rows))

    if Enum.any?(rows, &failed?(&1, args)) do
      Mix.raise("GraphQL 回放失败")
    end
  end

  def run(_args), do: Mix.raise("用法: mix graphql.complexity [--check]")

  defp credential_samples(ordinary) do
    source = "packages/contracts/operations/public.graphql"

    api =
      sample(
        "api",
        source,
        "AnalysisTrendsOverview",
        "query AnalysisTrendsOverview($community: String!) { analysisTrendsOverview(community: $community) { status } }",
        %{"community" => "home"}
      )

    mcp = [
      sample("mcp", source, "AnalysisTrendsOverview", api["document"], api["variables"]),
      sample(
        "mcp",
        source,
        "TicketPageInternal",
        "query TicketPageInternal($community: String!) { ticketPageInternal(community: $community) { entries { id title } } }",
        %{"community" => "home"}
      ),
      sample(
        "mcp",
        source,
        "Ticket",
        "query Ticket($community: String!) { ticket(community: $community, innerId: 1) { title } }",
        %{"community" => "home"}
      ),
      sample(
        "mcp",
        source,
        "CreateTicketFromPost",
        "mutation CreateTicketFromPost($community: String!, $postId: UUID!, $commandId: UUID!) { createTicketFromPost(community: $community, postId: $postId, commandId: $commandId) { id publicationState } }",
        %{
          "community" => "home",
          "postId" => "00000000-0000-4000-8000-000000000003",
          "commandId" => "00000000-0000-4000-8000-000000000001"
        }
      ),
      sample(
        "mcp",
        source,
        "AddTicketUpdate",
        "mutation AddTicketUpdate($community: String!, $id: UUID!, $commandId: UUID!) { addTicketUpdate(community: $community, id: $id, commandId: $commandId, body: \"Internal progress\", visibility: INTERNAL, expectedWorkflowVersion: 1) { workflowVersion updates { id body } } }",
        %{
          "community" => "home",
          "id" => "00000000-0000-4000-8000-000000000004",
          "commandId" => "00000000-0000-4000-8000-000000000002"
        }
      )
    ]

    dashboard_api =
      Enum.find(ordinary, &(&1["name"] == "AnalysisTrendsOverview")) ||
        Mix.raise("缺少 API 开放字段的 Dashboard 选择集")

    dashboard_api = %{dashboard_api | "entry" => "api", "kind" => "credential"}

    api_samples =
      for sample <- mcp do
        %{sample | "entry" => "api"}
      end

    validate_api_roots!(api_samples)
    [dashboard_api | api_samples ++ mcp]
  end

  defp validate_api_roots!(samples) do
    exposed =
      for root <- [:query, :mutation],
          {_identifier, field} <- Absinthe.Schema.lookup_type(Schema, root).fields,
          Absinthe.Type.meta(field, :open) == true,
          Absinthe.Type.meta(field, :experiment) != true,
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

    if not MapSet.subset?(covered, exposed) do
      Mix.raise("API 开放字段覆盖差异: #{inspect(MapSet.difference(covered, exposed))}")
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

    collected =
      for %{"kind" => "internal", "scenario" => "default", "source" => source, "name" => name} <-
            samples,
          path <- String.split(source, ", "),
          into: MapSet.new() do
        {path, name}
      end

    required = read_fixture!("required-internal-operations.json")

    missing =
      for {source, names} <- Enum.sort(required),
          name <- names,
          not MapSet.member?(collected, {source, name}) do
        "#{source}: #{name}"
      end

    if missing != [] do
      Mix.raise("缺少必测内部操作（#{length(missing)} 项）:\n" <> Enum.join(missing, "\n"))
    end
  end

  defp validate_pagination_samples!(samples) do
    collected = Enum.group_by(samples, &{&1["name"], &1["scenario"], &1["kind"]})
    manifest = read_fixture!("required-pagination-samples.json")

    required =
      budget_samples() ++
        large_page_samples(manifest["large_offset"]) ++
        direct_offset_samples(manifest["direct_offset"]) ++
        zero_cost_samples(manifest["zero_cost"]) ++
        cursor_ssr_samples(manifest["ssr_cursor"])

    errors =
      for {key, expected} <- required,
          actual = Map.get(collected, key, []),
          not sample_matches?(actual, expected) do
        {name, scenario, _kind} = key
        "#{name}: #{scenario} (期望 #{inspect(expected)})"
      end

    if errors != [] do
      Mix.raise("缺少或不符合清单的分页样本：\n" <> Enum.join(errors, "\n"))
    end
  end

  defp sample_matches?(
         [%{"entry" => "ordinary", "variables" => variables} = sample],
         {outcome, pagi, score}
       )
       when is_map(variables) do
    Map.get(sample, "expected", "success") == outcome and
      Map.fetch(variables, "pagi") === pagi and
      (is_nil(score) or sample["expected_score"] === score)
  end

  defp sample_matches?(_, _), do: false

  defp budget_samples do
    required = read_fixture!("pagination-budget-boundaries.json")

    for {name, %{"modes" => modes, "last_allowed" => last_allowed}} <- Enum.sort(required),
        mode <- modes,
        size <- [20, last_allowed, last_allowed + 1, 100] do
      outcome = if size <= last_allowed, do: "success", else: "complexity"
      {{name, boundary_scenario(mode, size), "generated"}, {outcome, page_input(mode, size), nil}}
    end
  end

  defp large_page_samples(%{"size" => size, "operations" => operations}) do
    for name <- operations do
      {{name, "caller-offset-#{size}", "generated"}, {"success", page_input("offset", size), nil}}
    end
  end

  defp direct_offset_samples(%{"sizes" => sizes, "operations" => operations}) do
    for name <- operations, size <- sizes do
      pagi = {:ok, %{"page" => 1, "size" => size}}
      {{name, "direct-offset-#{size}", "generated"}, {"success", pagi, nil}}
    end
  end

  defp zero_cost_samples(%{"sizes" => sizes, "operations" => operations}) do
    Enum.flat_map(Enum.sort(operations), fn {name, modes} ->
      default =
        {{name, "default", "fixture"}, {"success", :error, 1 + Pagi.platform_default_size()}}

      explicit =
        for mode <- modes, size <- sizes do
          {{name, "#{mode}-#{size}", "fixture"}, {"success", page_input(mode, size), 1 + size}}
        end

      [default | explicit]
    end)
  end

  defp cursor_ssr_samples(%{"revision" => revision, "articles" => articles}) do
    pagi = %{"cursor" => %{"first" => Pagi.platform_default_size(), "configRevision" => revision}}

    for name <- Enum.sort(Map.keys(articles)) do
      {{name, "cursor-route-inputs", "ssr"}, {"success", {:ok, pagi}, nil}}
    end
  end

  defp page_input("offset", size), do: {:ok, %{"offset" => %{"page" => 1, "size" => size}}}
  defp page_input("cursor", size), do: {:ok, %{"cursor" => %{"first" => size}}}

  defp boundary_scenario("offset", 20), do: "offset-20"
  defp boundary_scenario(mode, size), do: "budget-#{mode}-#{size}"

  defp read_fixture!(name) do
    @fixtures |> Path.join(name) |> File.read!() |> Jason.decode!()
  end

  defp analyze(%{"name" => name, "document" => document, "variables" => variables} = sample) do
    row = Map.drop(sample, ["document", "variables"])
    entry = Map.fetch!(%{"ordinary" => :ordinary, "api" => :api, "mcp" => :mcp}, sample["entry"])
    limit = Limits.max_complexity(entry)
    expected = Map.get(sample, "expected", "success")

    case ComplexityReplay.analyze(document, variables, name, Schema, limit) do
      {:ok, %{score: score, tokens: tokens, rejection: rejection} = result} ->
        token_limit = Limits.token_limit(:ordinary)

        outcome =
          outcome(expected, sample["expected_score"], score, rejection, tokens > token_limit)

        Map.merge(
          row,
          Map.merge(result, %{
            limit: limit,
            over_limit: rejection == :complexity,
            outcome: outcome,
            token_limit: token_limit,
            over_token_limit: tokens > token_limit
          })
        )

      {:error, reasons} ->
        Map.merge(row, %{errors: Enum.map(reasons, &format_error/1), outcome: :unexpected})
    end
  end

  defp format_error(reason) when is_binary(reason), do: reason
  defp format_error(reason), do: inspect(reason)

  defp outcome(_expected, _expected_score, _score, _rejection, true), do: :unexpected

  defp outcome(expected, expected_score, score, rejection, false)
       when is_nil(expected_score) or expected_score == score do
    case {expected, rejection} do
      {"success", nil} -> :success
      {"complexity", :complexity} -> :expected_rejection
      _ -> :unexpected
    end
  end

  defp outcome(_, _, _, _, _), do: :unexpected

  defp failed?(%{errors: _}, _args), do: true
  defp failed?(%{outcome: :unexpected}, ["--check"]), do: true
  defp failed?(_row, _args), do: false

  defp summary(rows) do
    stats =
      rows
      |> Enum.group_by(& &1["entry"])
      |> Map.new(fn {entry, entries} ->
        successes = Enum.filter(entries, &(&1.outcome == :success))
        rejections = Enum.filter(entries, &(&1.outcome == :expected_rejection))

        {entry,
         %{
           operations: entries |> Enum.uniq_by(& &1["name"]) |> length(),
           scenarios: length(entries),
           successes: length(successes),
           expected_rejections: length(rejections),
           failures: length(entries) - length(successes) - length(rejections),
           highest_score: Enum.max_by(successes, & &1.score, fn -> nil end),
           highest_tokens: Enum.max_by(successes, & &1.tokens, fn -> nil end),
           highest_rejected_score: Enum.max_by(rejections, & &1.score, fn -> nil end),
           highest_rejected_tokens: Enum.max_by(rejections, & &1.tokens, fn -> nil end)
         }}
      end)

    %{summary: stats, absinthe: to_string(Application.spec(:absinthe, :vsn))}
  end

  defp emit(data), do: data |> Jason.encode!() |> IO.puts()
end
