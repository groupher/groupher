defmodule GroupherServer.Observer.Findings.TicketProjectionFailure do
  @moduledoc """
  使用同一输入保存的 Ticket 与变更关联，核对失败尝试和尚未恢复的影响。

      Ticket failed inputs -> published or rebuilt changes -> unresolved impact
  """

  @behaviour GroupherServer.Observer.Findings.Detector

  alias GroupherServer.Observer
  alias Observer.Findings.{DiagnosticQuery, Snapshot, Window}

  @impl true
  def key, do: "ticket_projection_failure"

  @impl true
  def version, do: 1

  @impl true
  def detect(%Window{scope: {:community, _}} = window, _options) do
    with {:ok, {failed, recovered}} <- DiagnosticQuery.ticket_attempts(window) do
      # 已消费的变更 ID 不会重新分配。发布或重建均可证明这条变更已恢复。
      pending =
        Enum.filter(failed, &(&1.change_id && not MapSet.member?(recovered, &1.change_id)))

      unknown = Enum.filter(failed, &is_nil(&1.change_id))

      case pending ++ unknown do
        [] ->
          {:ok, []}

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

          {:ok,
           [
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
             |> Map.put(:evidence_metadata, metadata)
           ]}
      end
    end
  end

  def detect(_, _), do: {:error, :invalid_ticket_detector_context}

  defp unique_count(rows, field) do
    rows |> Enum.map(&Map.fetch!(&1, field)) |> Enum.reject(&is_nil/1) |> Enum.uniq() |> length()
  end

  defp unknown_impact_count(failed) do
    failed
    |> Enum.filter(&is_nil(&1.change_id))
    |> unique_count(:event_id)
  end

  @impl true
  def evidence(scope, finding, options), do: Snapshot.diagnostics(scope, finding, options)
end
