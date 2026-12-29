defmodule GroupherServer.Repo.Migrations.MonitorMcpEvidenceCompleteness do
  use Ecto.Migration
  import Ecto.Query

  def up do
    repo().stream(
      from(f in "findings",
        prefix: "monitor",
        where: f.source == "mcp",
        select: %{
          id: f.finding_id,
          refs: type(f.evidence_refs, {:array, Ecto.UUID}),
          count: f.occurrences,
          metadata: f.evidence_metadata,
          recurrence: f.recurrence_snapshot
        }
      )
    )
    |> Enum.each(fn row ->
      repo().update_all(from(f in "findings", prefix: "monitor", where: f.finding_id == ^row.id),
        set: [
          evidence_metadata: mark(row.metadata, row.refs, row.count),
          recurrence_snapshot: recurrence(row.recurrence)
        ]
      )
    end)

    repo().stream(
      from(s in "detector_states",
        prefix: "monitor",
        where: s.detector in ["mcp_parameter_error", "mcp_authorization_rate"],
        select: %{id: s.id, current: s.group_state, baseline: s.group_baseline}
      )
    )
    |> Enum.each(fn row ->
      repo().update_all(from(s in "detector_states", prefix: "monitor", where: s.id == ^row.id),
        set: [group_state: groups(row.current), group_baseline: groups(row.baseline)]
      )
    end)
  end

  def down do
    raise Ecto.MigrationError,
          "MCP evidence qualification is irreversible; restore the verified pre-upgrade backup"
  end

  # 一次性明确现存成员资格，不从实时调用重新构造历史快照。
  defp mark(metadata, refs, count) do
    complete =
      is_list(refs) and is_integer(count) and
        Enum.all?(refs, &match?({:ok, _}, Ecto.UUID.dump(&1))) and
        length(Enum.uniq_by(refs, &Ecto.UUID.dump/1)) == count

    Map.put(
      metadata || %{},
      "evidence_completeness",
      if(complete, do: "complete", else: "incomplete")
    )
  end

  defp recurrence(nil), do: nil

  defp recurrence(snapshot) do
    refs = if is_list(snapshot["evidence_refs"]), do: snapshot["evidence_refs"], else: []
    snapshot |> Map.put("evidence_refs", refs) |> mark(refs, snapshot["occurrences"])
  end

  defp groups(groups) do
    Map.new(groups || %{}, fn {key, group} ->
      value =
        case group["snapshot"] do
          snapshot when is_map(snapshot) ->
            snapshot =
              snapshot
              |> Map.put(
                "evidence_metadata",
                mark(
                  snapshot["evidence_metadata"],
                  snapshot["evidence_refs"],
                  snapshot["occurrences"]
                )
              )
              |> Map.put("recurrence_snapshot", recurrence(snapshot["recurrence_snapshot"]))

            Map.put(group, "snapshot", snapshot)

          _ ->
            group
        end

      {key, value}
    end)
  end
end
