defmodule GroupherServer.Monitor.Mcp.ProducerHealth do
  @moduledoc """
  从独立认证通道读取托管 MCP 生产者的投递覆盖证明。

      Phoenix -> 独立服务身份 -> Worker 健康读取 -> 窗口资格

  isolate 内的证明只有在显式声明单一受管 Worker 时有效。结果不包含平台调用数量。
  """
  alias GroupherServer.ServiceAuth
  @scope "mcp:health:read"

  @doc "独立于摘要 POST 读取投递前沿；未声明拓扑、读取失败和无效证明均保留未知原因。"
  def read do
    config = Application.get_env(:groupher_server, __MODULE__, [])

    with :single_managed_worker <- Keyword.get(config, :topology),
         endpoint when is_binary(endpoint) <- Keyword.get(config, :endpoint),
         {:ok, token} <- ServiceAuth.client_token(endpoint, [@scope]),
         {:ok, %{status: 200, body: body}} <-
           Req.get(endpoint,
             headers: [{"authorization", "Bearer #{token}"}],
             receive_timeout: 2_000,
             connect_options: [timeout: 1_000],
             retry: false,
             redirect: false
           ) do
      validate(body, DateTime.utc_now())
    else
      nil -> unavailable(:producer_topology_unverified)
      :unverified -> unavailable(:producer_topology_unverified)
      topology when is_atom(topology) -> unavailable(:producer_topology_unverified)
      _ -> unavailable(:producer_unreachable)
    end
  rescue
    _ -> unavailable(:producer_unreachable)
  end

  @doc "校验固定协议、时间顺序及计数守恒；输出仅含覆盖和资格，不泄露平台计数。"
  def validate(body, now) when is_map(body) do
    with %{
           "protocol_version" => 1,
           "producer_id" => id,
           "state" => state,
           "pending_count" => pending,
           "failed_count" => failed,
           "started_count" => started_count,
           "acknowledged_count" => acknowledged
         } <- body,
         {:ok, _} <- Ecto.UUID.cast(id),
         true <- state in ["healthy", "pending", "failed", "unverified"],
         true <-
           Enum.all?(
             [pending, failed, started_count, acknowledged],
             &(is_integer(&1) and &1 >= 0)
           ),
         true <- acknowledged + pending + failed <= started_count,
         {:ok, started, _} <- DateTime.from_iso8601(body["started_at"]),
         {:ok, observed, _} <- DateTime.from_iso8601(body["observed_at"]),
         {:ok, frontier, _} <- DateTime.from_iso8601(body["confirmed_until"]),
         true <- DateTime.compare(started, frontier) != :gt,
         true <- DateTime.compare(frontier, observed) != :gt,
         true <- DateTime.diff(now, observed, :millisecond) in -5_000..5_000,
         true <-
           consistent?(state, pending, failed, started_count, acknowledged, frontier, observed) do
      {:ok,
       %{
         verified: state != "unverified",
         reason: reason(state),
         state: state,
         producer_id: id,
         coverage_from: started,
         covered_until: frontier,
         observed_at: observed
       }}
    else
      _ -> unavailable(:producer_protocol_invalid)
    end
  rescue
    _ -> unavailable(:producer_protocol_invalid)
  end

  def validate(_, _), do: unavailable(:producer_protocol_invalid)

  @doc "只有已核验且完整覆盖的窗口可用于判定；失败前沿后的样本不得判为正常。"
  def qualify(%{verified: true} = report, from, until) do
    cond do
      DateTime.before?(from, report.coverage_from) ->
        {:ok, :producer_coverage_started_late}

      DateTime.after?(until, report.covered_until) ->
        {:ok, report.reason || :producer_delivery_pending}

      true ->
        {:ok, :complete}
    end
  end

  def qualify(report, _, _), do: {:ok, report.reason || :producer_topology_unverified}

  defp consistent?("healthy", 0, 0, started, started, frontier, observed) do
    DateTime.compare(frontier, observed) == :eq
  end

  defp consistent?("pending", pending, 0, started, ack, _, _) do
    pending > 0 and ack + pending == started
  end

  defp consistent?("failed", pending, failed, started, ack, _, _) do
    failed > 0 and ack + pending + failed == started
  end

  defp consistent?("unverified", _, _, _, _, _, _), do: true
  defp consistent?(_, _, _, _, _, _, _), do: false
  defp reason("healthy"), do: nil
  defp reason("pending"), do: :producer_delivery_pending
  defp reason("failed"), do: :producer_delivery_failed
  defp reason("unverified"), do: :producer_topology_unverified

  defp unavailable(reason) do
    {:ok,
     %{
       verified: false,
       reason: reason,
       state: "unverified",
       coverage_from: nil,
       covered_until: nil
     }}
  end
end
