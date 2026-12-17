defmodule GroupherServer.Observer.Mcp.Query do
  @moduledoc """
  Traces 与 MCP Detector 共用 UTC 半开窗口及入库截止条件。

      时间窗口与公开筛选 -> Mcp.Query -> Traces 或 Detector
  """
  import Ecto.Query

  alias GroupherServer.Observer
  alias Observer.Mcp.Model.Call

  @dimensions ~w(tool result failure_stage failure_field error_code request_id login community_slug community_id client transport mcp_release api_release intent)a

  @doc "将公开筛选和时间边界编译为 MCP 调用查询。"
  def scoped(
        %{window_start: start_at, window_end: end_at, visible_until: visible_until} = filters
      ) do
    # A moving retention cutoff limits the rows without changing the cursor's fixed window.
    start_at =
      case filters[:retained_after] do
        %DateTime{} = cutoff -> Enum.max([start_at, cutoff], DateTime)
        nil -> start_at
      end

    base =
      from(call in Call,
        where:
          call.environment == ^Observer.Findings.Window.environment() and
            call.occurred_at >= ^start_at and call.occurred_at < ^end_at and
            call.inserted_at <= ^visible_until
      )

    filtered =
      Enum.reduce(@dimensions, base, fn key, query ->
        case filters[key] do
          nil -> query
          value -> where(query, [call], field(call, ^key) == ^value)
        end
      end)

    if filters[:missing_failure_field] == true do
      where(filtered, [call], is_nil(call.failure_field))
    else
      filtered
    end
  end

  @doc "将列表位置绑定到固定的时间和筛选条件。"
  def fingerprint(filters) do
    filters
    |> Map.take([:category, :missing_failure_field, :periods | @dimensions])
    |> Enum.reject(fn {_, value} -> is_nil(value) end)
    |> Map.new()
    |> Map.put(:environment, Observer.Findings.Window.environment())
    |> Enum.sort()
    |> :erlang.term_to_binary()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.url_encode64(padding: false)
  end
end
