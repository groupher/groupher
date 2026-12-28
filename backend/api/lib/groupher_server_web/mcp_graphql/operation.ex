defmodule GroupherServerWeb.McpGraphql.Operation do
  @moduledoc """
  Validates the fixed MCP operation documents before Absinthe resolves them.

  MCP is an operation-scoped transport, not a general GraphQL client. The parser
  comparison rejects aliases, fragments, extra selections, extra root fields and
  multiple named operations.

  Raw GraphQL document -> Parse.run/2 -> fixed AST comparison -> resolver
  """

  alias Absinthe.Language.{Document, OperationDefinition}
  alias Absinthe.Phase.Parse

  @identity_name "CurrentUser"
  @communities_name "McpAuthorizedCommunities"
  @analysis_name "McpAnalysisTrendsOverview"
  @analysis_pages_name "McpAnalysisTrendPages"
  @analysis_sources_name "McpAnalysisTrendSources"
  @analysis_traffic_name "McpAnalysisTrendTraffic"

  @identity_document """
  query CurrentUser {
    sessionState {
      isValid
      user {
        login
      }
    }
  }
  """

  @analysis_document """
  query McpAnalysisTrendsOverview($community: String!, $days: Int) {
    analysisTrendsOverview(community: $community, days: $days) {
      status
      range {
        days
        startAt
        endAt
      }
      summary {
        pageviews {
          value
        }
        visitors {
          value
        }
      }
    }
  }
  """

  @analysis_pages_document """
  query McpAnalysisTrendPages($community: String!, $days: Int, $dimension: AnalysisTrendPagesDimension!) {
    analysisTrendPages(community: $community, days: $days, dimension: $dimension) {
      status
      items {
        value
        label
        metrics {
          visitors
          visits
          views
          bounceRate
          visitDuration
        }
      }
      error {
        code
        message
        section
        providerStatus
      }
    }
  }
  """

  @analysis_sources_document """
  query McpAnalysisTrendSources($community: String!, $days: Int, $dimension: AnalysisTrendSourcesDimension!) {
    analysisTrendSources(community: $community, days: $days, dimension: $dimension) {
      status
      items {
        value
        label
        metrics {
          visitors
          visits
          views
        }
      }
      error {
        code
        message
        section
        providerStatus
      }
    }
  }
  """

  @analysis_traffic_document """
  query McpAnalysisTrendTraffic($community: String!, $days: Int) {
    analysisTrendTraffic(community: $community, days: $days) {
      status
      timezone
      cells {
        weekday
        hour
        visitors
        visits
        views
      }
      error {
        code
        message
        section
        providerStatus
      }
    }
  }
  """

  @communities_document """
  query McpAuthorizedCommunities {
    mcpAuthorizedCommunities {
      slug
      title
      capabilities
    }
  }
  """

  @discovery_name "McpCommunityCapabilities"
  @discovery_document """
  query McpCommunityCapabilities($community: String!) {
    mcpCommunityCapabilities(community: $community)
  }
  """

  @doc "Returns the fixed document for the isolated discovery experiment."
  def discovery_document, do: @discovery_document

  @doc "Identifies the internal discovery operation after fixed document validation."
  def discovery?(operation), do: operation == @discovery_name

  @operations %{
    @identity_name => {@identity_document, "identity.read"},
    @communities_name => {@communities_document, "identity.read"},
    @analysis_name => {@analysis_document, "analysis.web.read"},
    @analysis_pages_name => {@analysis_pages_document, "analysis.web.read"},
    @analysis_sources_name => {@analysis_sources_document, "analysis.web.read"},
    @analysis_traffic_name => {@analysis_traffic_document, "analysis.web.read"}
  }

  def names, do: Map.keys(@operations)

  @doc "读取固定操作的原始文档，供合约回放使用。"
  def document(name), do: elem(Map.fetch!(@operations, name), 0)

  @doc "Validates one MCP GraphQL request against the operation and community authorization."
  def validate(params, authorization) do
    with {:ok, _} <- single_operation(params),
         {:ok, query} <- query(params),
         {:ok, operation} <- parse(query),
         {:ok, document, action} <- fixed_operation(operation.name),
         {:ok, _} <- operation_name(params, operation.name),
         {:ok, _} <- same_shape(operation, normalized_operation(document)) do
      case variables(params, operation.name, authorization) do
        {:ok, _} -> {:ok, operation.name}
        {:error, :community_mismatch} -> {:error, {:community_mismatch, action}}
        error -> error
      end
    end
  end

  def action(@discovery_name), do: "analysis.web.read"
  def action(name), do: elem(Map.fetch!(@operations, name), 1)

  defp single_operation(%{"_json" => _}), do: {:error, :batch}
  defp single_operation(%{"operations" => _}), do: {:error, :batch}
  defp single_operation(_), do: {:ok, :single}

  defp query(%{"query" => query}) when is_binary(query) and byte_size(query) > 0, do: {:ok, query}
  defp query(_), do: {:error, :malformed}

  defp parse(query) do
    case Parse.run(query, []) do
      {:ok, %{input: %Document{definitions: [%OperationDefinition{} = operation]}}} ->
        {:ok, operation}

      {:ok, %{input: %Document{definitions: definitions}}} when length(definitions) > 1 ->
        {:error, :operation_not_allowed}

      _ ->
        {:error, :malformed}
    end
  end

  defp fixed_operation(@discovery_name) do
    if Application.get_env(:groupher_server, :mcp_discovery_experiment, false) do
      {:ok, @discovery_document, action(@discovery_name)}
    else
      {:error, :operation_not_allowed}
    end
  end

  defp fixed_operation(name) do
    case Map.fetch(@operations, name) do
      {:ok, {document, action}} -> {:ok, document, action}
      :error -> {:error, :operation_not_allowed}
    end
  end

  defp normalized_operation(document) do
    {:ok, %{input: %Document{definitions: [operation]}}} = Parse.run(document, [])
    normalize(operation)
  end

  defp operation_name(%{"operationName" => nil}, _), do: {:ok, :matched}
  defp operation_name(%{"operationName" => name}, name), do: {:ok, :matched}
  defp operation_name(%{"operationName" => _}, _), do: {:error, :operation_not_allowed}
  defp operation_name(_, _), do: {:ok, :matched}

  defp same_shape(operation, expected) do
    if normalize(operation) == expected do
      {:ok, :matched}
    else
      {:error, :operation_not_allowed}
    end
  end

  defp variables(params, @discovery_name, authorization) do
    case params["variables"] do
      %{"community" => community} = vars when map_size(vars) == 1 and is_binary(community) ->
        if community_allowed?(authorization, community) do
          {:ok, :matched}
        else
          {:error, :community_mismatch}
        end

      _ ->
        {:error, :malformed}
    end
  end

  defp variables(params, name, _authorization) when name in [@identity_name, @communities_name] do
    case params["variables"] do
      nil -> {:ok, :matched}
      variables when is_map(variables) and map_size(variables) == 0 -> {:ok, :matched}
      _ -> {:error, :malformed}
    end
  end

  defp variables(params, name, authorization)
       when name in [@analysis_name, @analysis_traffic_name] do
    variables = params["variables"]
    community = if is_map(variables), do: Map.get(variables, "community")

    cond do
      not is_map(variables) ->
        {:error, :malformed}

      not Enum.all?(Map.keys(variables), &(&1 in ["community", "days"])) ->
        {:error, :malformed}

      not community_allowed?(authorization, community) ->
        {:error, :community_mismatch}

      not valid_days?(Map.get(variables, "days", 7)) ->
        {:error, :malformed}

      true ->
        {:ok, :matched}
    end
  end

  defp variables(params, @analysis_pages_name, authorization) do
    analysis_dimension_variables(
      params,
      authorization,
      ["PATH", "ENTRY", "EXIT", "TITLE", "QUERY"]
    )
  end

  defp variables(params, @analysis_sources_name, authorization) do
    analysis_dimension_variables(params, authorization, ["REFERRER", "CHANNEL", "DOMAIN"])
  end

  defp variables(_, _, _), do: {:error, :operation_not_allowed}

  defp analysis_dimension_variables(params, authorization, dimensions) do
    variables = params["variables"]
    community = if is_map(variables), do: Map.get(variables, "community")
    dimension = if is_map(variables), do: Map.get(variables, "dimension")

    cond do
      not is_map(variables) ->
        {:error, :malformed}

      not Enum.all?(Map.keys(variables), &(&1 in ["community", "days", "dimension"])) ->
        {:error, :malformed}

      not community_allowed?(authorization, community) ->
        {:error, :community_mismatch}

      not valid_days?(Map.get(variables, "days", 7)) ->
        {:error, :malformed}

      dimension not in dimensions ->
        {:error, :malformed}

      true ->
        {:ok, :matched}
    end
  end

  defp valid_days?(days), do: is_integer(days) and days in 1..90

  defp normalize(%{__struct__: _} = node) do
    node
    |> Map.from_struct()
    |> Map.delete(:loc)
    |> Map.new(fn {key, value} -> {key, normalize(value)} end)
  end

  defp normalize(map) when is_map(map) do
    Map.new(map, fn {key, value} -> {key, normalize(value)} end)
  end

  defp normalize(list) when is_list(list), do: Enum.map(list, &normalize/1)
  defp normalize(value), do: value

  defp community_allowed?(%{grants: grants}, community) when is_binary(community) do
    Enum.any?(grants || [], &(&1.community && &1.community.slug == community))
  end

  defp community_allowed?(_, _), do: false
end
