defmodule GroupherServer.Monitor.Findings.TicketProjectionFailure do
  @moduledoc """
  使用同一输入保存的 Ticket 与变更关联，核对失败尝试和尚未恢复的影响。

      Ticket failed inputs -> published or rebuilt changes -> unresolved impact
  """

  @behaviour GroupherServer.Monitor.Findings.Detector

  alias GroupherServer.Monitor
  alias Monitor.Findings.{DiagnosticQuery, Snapshot, Window}

  @impl true
  def key, do: "ticket_projection_failure"

  @impl true
  def version, do: 1

  @impl true
  def detect(window, options) do
    case evaluate(window, options) do
      {:ok, result} -> {:ok, Monitor.Logs.Health.qualify(result, window, options)}
      {:error, _} = error -> error
    end
  end

  defp evaluate(%Window{} = window, _options) do
    with {:ok, sample_count} <- DiagnosticQuery.sample_count(window, "ticket_projection"),
         {:ok, {failed, recovered, missing}} <- DiagnosticQuery.ticket_attempts(window) do
      historical_count =
        failed
        |> Enum.uniq_by(& &1.event_id)
        |> Enum.count(&DateTime.before?(&1.occurred_at, window.from))

      sample_count = sample_count + historical_count

      # 已消费的变更 ID 不会重新分配。发布或重建均可证明这条变更已恢复。
      pending =
        Enum.filter(failed, &(&1.change_id && not MapSet.member?(recovered, &1.change_id)))

      unknown = Enum.filter(failed, &is_nil(&1.change_id))

      case pending ++ unknown do
        [] ->
          outcome =
            cond do
              missing != [] ->
                :insufficient

              failed != [] ->
                :recovered

              sample_count > 0 ->
                :recovered

              true ->
                :insufficient
            end

          {:ok,
           %{
             authoritative: missing == [] and failed != [],
             validity: if(sample_count > 0, do: :valid, else: :insufficient),
             sample_count: sample_count,
             groups: [
               %{
                 source: "logs",
                 component: "ticket_projection",
                 reason: "projection_failed",
                 outcome: outcome,
                 sample_count: sample_count
               }
             ],
             policy: %{
               step_seconds: 300,
               trigger_windows: 1,
               recovery_windows: 1,
               cooldown_seconds: 0
             }
           }}

        impact ->
          matched = Enum.uniq_by(failed, & &1.event_id)
          pending_refs = MapSet.new(pending, & &1.event_id)
          unknown_refs = MapSet.new(unknown, & &1.event_id)

          metadata =
            Map.new(matched, fn event ->
              status =
                cond do
                  MapSet.member?(pending_refs, event.event_id) -> "unresolved"
                  MapSet.member?(unknown_refs, event.event_id) -> "unknown_impact"
                  true -> "no_pending_input"
                end

              {event.event_id, %{"detected_status" => status}}
            end)

          candidate =
            Snapshot.candidate(
              "ticket_projection",
              "projection_failed",
              "Ticket 投影持续失败",
              matched,
              %{
                "failed_attempts" => length(matched),
                "tickets" => unique_count(impact, :ticket_id),
                "pending_changes" => unique_count(impact, :change_id),
                "unknown_impact_attempts" => unknown_impact_count(failed)
              }
            )
            |> Map.put(
              :evidence_metadata,
              Map.put(
                metadata,
                "outstanding",
                Monitor.Findings.LogOutstanding.encode(pending ++ unknown, metadata)
              )
            )
            |> Monitor.Findings.LogOutstanding.retain_unknown(missing)

          {:ok,
           %{
             groups: [
               %{
                 source: "logs",
                 component: "ticket_projection",
                 reason: "projection_failed",
                 outcome: :hit,
                 sample_count: sample_count,
                 candidate: candidate
               }
             ],
             authoritative: failed != [],
             validity: if(sample_count > 0, do: :valid, else: :insufficient),
             sample_count: sample_count,
             policy: %{
               step_seconds: 300,
               trigger_windows: 1,
               recovery_windows: 1,
               cooldown_seconds: 0
             }
           }}
      end
    end
  end

  defp unique_count(rows, field) do
    rows |> Enum.map(&Map.fetch!(&1, field)) |> Enum.reject(&is_nil/1) |> Enum.uniq() |> length()
  end

  defp unknown_impact_count(failed) do
    failed
    |> Enum.filter(&is_nil(&1.change_id))
    |> unique_count(:event_id)
  end

  @impl true
  def evidence(scope, finding, options), do: Snapshot.logs(scope, finding, options)
end
