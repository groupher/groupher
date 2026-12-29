defmodule GroupherServer.Monitor.Findings.Snapshot do
  @moduledoc """
  将检测候选绑定到实际证据，并按检测时间窗在原始事件中分页。

      Detector candidate -> event references -> paged evidence
  """

  alias GroupherServer.{Accounts, Monitor}
  alias Monitor.Findings.{Cursor, DiagnosticQuery, Window}

  @doc "建立社区事件候选的稳定分组与样本标识。"
  def candidate(component, reason, title, events, metrics) do
    first = Enum.min_by(events, & &1.occurred_at, DateTime).occurred_at
    last = Enum.max_by(events, & &1.occurred_at, DateTime).occurred_at

    %{
      source: "logs",
      component: component,
      title: title,
      reason: reason,
      occurrences: length(events),
      metrics: metrics,
      evidence_refs: events |> Enum.map(& &1.event_id) |> Enum.uniq(),
      evidence_metadata: %{"outstanding" => Monitor.Findings.LogOutstanding.encode(events)},
      first_seen_at: first,
      last_seen_at: last
    }
  end

  @doc "读取相同社区、原时间窗和已授权筛选下的证据。"
  def logs(scope, finding, options, keep_receipt_identity? \\ false)

  def logs(scope, finding, options, keep_receipt_identity?) do
    {:ok, identity} = Window.identity(scope)
    community_id = identity.community_id || :global
    filters = Map.take(options, [:ticket_id, :login])
    binding = {identity, Cursor.snapshot_token(finding), filters}

    with {:ok, after_cursor} <- Cursor.decode(binding, Map.get(options, :cursor)),
         {:ok, limit} <- page_limit(options),
         {:ok, filter} <- evidence_filter(filters) do
      retained_after = DateTime.add(DateTime.utc_now(), -retention_days(), :day)

      rows =
        DiagnosticQuery.evidence(
          community_id,
          finding,
          filter,
          after_cursor,
          retained_after,
          limit
        )

      page = Enum.take(rows, limit)
      inputs = evidence_inputs(community_id, finding.component, page, filter)
      {recovered, rechecked_at} = evidence_recovery(community_id, finding, inputs)

      entries =
        Enum.map(page, fn event ->
          metadata = Map.get(finding.evidence_metadata, event.event_id, %{})
          edges = annotate_inputs(Map.get(inputs, event.event_id, []), recovered)

          event
          |> Map.put(:detected_status, metadata["detected_status"])
          |> Map.put(:inputs, edges)
          |> Map.put(:current_status, input_status(edges))
          |> Map.put(:rechecked_at, rechecked_at)
          |> Map.update!(:operation_ref, &(&1 || metadata["operation_ref"]))
          |> remove_receipt_identity(keep_receipt_identity?)
        end)

      last = List.last(entries)

      with {:ok, cursor} <- Cursor.encode(binding, last && {0, last.occurred_at, last.event_id}) do
        {:ok,
         %{
           entries: entries,
           has_next_page: length(rows) > limit,
           end_cursor: cursor,
           evidence_complete:
             DiagnosticQuery.evidence_complete?(community_id, finding, retained_after),
           evidence_expired:
             DiagnosticQuery.evidence_expired?(community_id, finding, retained_after),
           retained_after: retained_after
         }}
      end
    end
  end

  defp remove_receipt_identity(event, true), do: event
  defp remove_receipt_identity(event, false), do: Map.delete(event, :receipt_identity)

  defp evidence_inputs(community_id, "ticket_projection", page, filters) do
    refs = Enum.map(page, & &1.event_id)
    DiagnosticQuery.evidence_inputs(community_id, refs, filters)
  end

  defp evidence_inputs(_community_id, _component, _page, _filters), do: %{}

  defp evidence_recovery(community_id, %{component: "ticket_projection"} = finding, inputs) do
    changes =
      inputs
      |> Map.values()
      |> List.flatten()
      |> Enum.map(& &1.change_id)
      |> Enum.uniq()

    now = DateTime.utc_now(:second)

    recovered =
      DiagnosticQuery.evidence_recovered(
        community_id,
        changes,
        finding.first_seen_at,
        DateTime.add(now, 1, :second)
      )

    {recovered, now}
  end

  defp evidence_recovery(_community_id, _finding, _inputs), do: {MapSet.new(), nil}

  defp annotate_inputs(inputs, recovered) do
    Enum.map(inputs, fn input ->
      status = if MapSet.member?(recovered, input.change_id), do: "recovered", else: "unresolved"

      input
      |> Map.delete(:change_id)
      |> Map.put(:current_status, status)
    end)
  end

  defp input_status([]), do: nil

  defp input_status(edges) do
    if Enum.all?(edges, &(&1.current_status == "recovered")), do: "recovered", else: "unresolved"
  end

  @doc "校验发现与证据查询的分页大小。"
  def page_limit(options) do
    case Map.get(options, :limit, Map.get(options, :first, 25)) do
      size when is_integer(size) and size in 1..50 -> {:ok, size}
      _ -> {:error, :invalid_finding_page_size}
    end
  end

  defp evidence_filter(filters) do
    with {:ok, ticket_id} <- ticket_id(filters[:ticket_id]),
         {:ok, initiator_key} <- initiator(filters[:login]) do
      {:ok, %{ticket_id: ticket_id, initiator_key: initiator_key}}
    end
  end

  defp ticket_id(nil), do: {:ok, nil}

  defp ticket_id(id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> {:ok, id}
      :error -> {:error, :invalid_finding_filter}
    end
  end

  defp initiator(nil), do: {:ok, nil}

  defp initiator(login) when is_binary(login) and byte_size(login) in 1..512 do
    case Accounts.front_desk_user(login, mode: :internal, view: :default) do
      {:ok, user} -> {:ok, Integer.to_string(user.id)}
      _ -> {:ok, "unmatched"}
    end
  end

  defp initiator(_), do: {:error, :invalid_finding_filter}

  defp retention_days do
    Application.fetch_env!(:groupher_server, :logger_retention_days)
  end
end
