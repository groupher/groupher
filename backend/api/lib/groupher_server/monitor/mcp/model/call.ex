defmodule GroupherServer.Monitor.Mcp.Model.Call do
  @moduledoc """
  托管 MCP 工具调用摘要。调用标识来自托管 Worker，重复投递沿用同一标识。

      托管 Worker 摘要 -> Call.changeset -> monitor.mcp_calls
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.monitor()
  alias GroupherServer.Monitor
  alias Monitor.Findings.Window

  @primary_key {:call_id, :binary_id, autogenerate: false}
  @fields [
    :call_id,
    :request_id,
    :tool,
    :entry_tool,
    :operation,
    :exposure,
    :occurred_at,
    :duration_ms,
    :result,
    :failure_stage,
    :failure_field,
    :error_code,
    :upstream_result,
    :login,
    :community_slug,
    :community_id,
    :client,
    :client_version,
    :transport,
    :summary,
    :mcp_release,
    :api_release,
    :intent,
    :feedback_subject
  ]
  @required ~w(call_id tool occurred_at duration_ms result transport)a
  @external_resource Path.expand(
                       "../../../../../../../packages/contracts/operations/operations.generated.json",
                       __DIR__
                     )
  @operations @external_resource |> File.read!() |> Jason.decode!()
  @call_contract for(
                   {key, entry} <- @operations,
                   do:
                     Map.put(
                       entry["observation"] || %{},
                       "tool",
                       key |> String.split(".") |> List.last() |> Macro.underscore()
                     )
                 ) ++ [%{"tool" => "find_queries"}]

  @tools Enum.map(@call_contract, & &1["tool"])
  @summary_fields Map.new(@call_contract, &{&1["tool"], &1["summary"] || %{}})
  @feedback_tools for(%{"tool" => tool, "feedback" => true} <- @call_contract, do: tool)
  @dimension_values @call_contract
                    |> Enum.flat_map(&Map.get(&1["summary"] || %{}, "dimension", []))
                    |> Enum.uniq()
  @results ~w(success rejected failed unavailable unknown)
  @errors ~w(analysis_unavailable graphql_error invalid_credential invalid_enum invalid_input permission_denied rate_limited response_unavailable upstream_body_unavailable upstream_invalid_response upstream_timeout upstream_unavailable)

  schema "mcp_calls" do
    field(:environment, :string)
    field(:request_id, :string)
    field(:tool, :string)
    field(:entry_tool, :string)
    field(:operation, :string)
    field(:exposure, :string)
    field(:occurred_at, :utc_datetime_usec)
    field(:duration_ms, :integer)
    field(:result, :string)
    field(:failure_stage, :string)
    field(:failure_field, :string)
    field(:error_code, :string)
    field(:upstream_result, :string)
    field(:login, :string)
    field(:community_slug, :string)
    field(:community_id, :integer)
    field(:client, :string)
    field(:client_version, :string)
    field(:transport, :string)
    field(:summary, :map)
    field(:mcp_release, :string)
    field(:api_release, :string)
    field(:intent, :string)
    field(:feedback_subject, :string, redact: true)

    timestamps(updated_at: false, type: :utc_datetime_usec)
  end

  @doc "外部合同允许记录的工具、摘要及反馈。"
  def contract, do: @call_contract

  @doc "验证托管 Worker 的摘要字段及可公开标识。"
  def changeset(attrs) do
    %__MODULE__{environment: Window.environment()}
    |> cast(attrs, @fields)
    |> validate_required(@required)
    |> validate_inclusion(:tool, @tools)
    |> validate_operation_binding()
    |> validate_inclusion(:result, @results)
    |> validate_inclusion(:transport, ["http"])
    |> validate_inclusion(
      :failure_stage,
      ~w(parameter authentication authorization quota execution delivery)
    )
    |> validate_inclusion(:failure_field, ~w(community days dimension))
    |> validate_inclusion(:error_code, @errors)
    |> validate_inclusion(:upstream_result, @results -- ["unknown"])
    |> validate_number(:duration_ms,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 2_147_483_647
    )
    |> identifier(:request_id, 128)
    |> identifier(:login, 64)
    |> identifier(:community_slug, 128)
    |> validate_number(:community_id,
      greater_than: 0,
      less_than_or_equal_to: 9_223_372_036_854_775_807
    )
    |> validate_community()
    |> identifier(:client, 64)
    |> identifier(:client_version, 32)
    |> identifier(:mcp_release, 100)
    |> identifier(:api_release, 100)
    |> validate_inclusion(:intent, ~w(view compare inspect))
    |> validate_format(:feedback_subject, ~r/\A[a-f0-9]{64}\z/)
    |> validate_feedback_subject()
    |> validate_summary()
  end

  defp validate_operation_binding(changeset) do
    case Enum.map([:tool, :entry_tool, :operation, :exposure], &get_field(changeset, &1)) do
      ["find_queries", "find_queries", "McpCommunityCapabilities", nil] ->
        changeset

      ["analysis_trend_sources", "run_query", "McpAnalysisTrendSources", "discoverable"] ->
        changeset

      [tool, nil, nil, nil] when tool != "find_queries" ->
        changeset

      _ ->
        add_error(changeset, :entry_tool, "does not match the registered operation")
    end
  end

  defp validate_community(changeset) do
    if get_field(changeset, :community_id) do
      validate_required(changeset, [:community_slug, :request_id])
    else
      changeset
    end
  end

  defp validate_feedback_subject(changeset) do
    if get_field(changeset, :tool) in @feedback_tools and
         get_field(changeset, :result) == "success" do
      changeset
    else
      if get_field(changeset, :feedback_subject) do
        add_error(changeset, :feedback_subject, "requires a successful supported call")
      else
        changeset
      end
    end
  end

  defp identifier(changeset, key, max) do
    changeset
    |> validate_length(key, max: max)
    |> validate_format(key, ~r/\A[A-Za-z0-9_.-]+\z/)
  end

  defp validate_summary(changeset) do
    summary_fields = Map.get(@summary_fields, get_field(changeset, :tool), %{})
    days_range = summary_fields["days"]
    dimensions = Map.get(summary_fields, "dimension", [])

    validate_change(changeset, :summary, fn :summary, summary ->
      valid? =
        Enum.all?(summary, fn
          {"days", days} -> within_days_range?(days, days_range)
          {"dimension", value} -> value in dimensions
          {"received", value} -> dimensions != [] and value in @dimension_values
          {"allowed", values} -> dimensions != [] and values == dimensions
          _ -> false
        end)

      if valid?, do: [], else: [summary: "invalid fields"]
    end)
  end

  defp within_days_range?(days, [min, max]), do: is_integer(days) and days in min..max
  defp within_days_range?(_, _), do: false
end
