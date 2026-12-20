defmodule GroupherServer.Repo.Migrations.MonitorLogOutstanding do
  use Ecto.Migration
  import Ecto.Query

  def up do
    repo = repo()

    for row <-
          repo.all(
            from(f in "findings",
              prefix: "monitor",
              where: f.source == "logs",
              select: %{
                id: type(f.finding_id, Ecto.UUID),
                refs: type(f.evidence_refs, {:array, Ecto.UUID}),
                metadata: f.evidence_metadata,
                recurrence: f.recurrence_snapshot,
                environment: f.environment,
                community: f.community_id,
                recovered: f.evaluation_status == "recovered"
              }
            )
          ) do
      metadata =
        update_metadata(row.metadata, row.refs, row.environment, row.community, row.recovered)

      recurrence =
        if is_map(row.recurrence) do
          Map.put(
            row.recurrence,
            "evidence_metadata",
            update_metadata(
              row.recurrence["evidence_metadata"],
              row.recurrence["evidence_refs"],
              row.environment,
              row.community,
              false
            )
          )
        else
          row.recurrence
        end

      repo.update_all(
        from(f in "findings", prefix: "monitor", where: f.finding_id == type(^row.id, Ecto.UUID)),
        set: [evidence_metadata: metadata, recurrence_snapshot: recurrence]
      )
    end

    for state <-
          repo.all(
            from(s in "detector_states",
              prefix: "monitor",
              where: s.detector in ["command_pending", "ticket_projection_failure"],
              select: %{
                id: s.id,
                environment: s.environment,
                community: s.community_id,
                current: s.group_state,
                baseline: s.group_baseline
              }
            )
          ) do
      transform = fn groups ->
        Map.new(groups || %{}, fn {key, group} ->
          snapshot = group["snapshot"]

          updated =
            if is_map(snapshot) do
              metadata =
                update_metadata(
                  snapshot["evidence_metadata"],
                  snapshot["evidence_refs"],
                  state.environment,
                  state.community,
                  group["active"] == false
                )

              Map.put(group, "snapshot", Map.put(snapshot, "evidence_metadata", metadata))
            else
              group
            end

          {key, updated}
        end)
      end

      repo.update_all(from(s in "detector_states", prefix: "monitor", where: s.id == ^state.id),
        set: [group_state: transform.(state.current), group_baseline: transform.(state.baseline)]
      )
    end
  end

  defp update_metadata(metadata, refs, environment, community, recovered) do
    outstanding =
      if recovered do
        %{}
      else
        (refs || [])
        |> Enum.reject(fn ref ->
          get_in(metadata || %{}, [ref, "detected_status"]) in [
            "no_pending_input",
            "recovered",
            "confirmed"
          ]
        end)
        |> Map.new(fn ref ->
          query =
            from(e in "log_events",
              prefix: "monitor",
              where: e.event_id == type(^ref, Ecto.UUID) and e.environment == ^environment,
              select: %{
                event_id: type(e.event_id, Ecto.UUID),
                occurred_at: type(e.occurred_at, :utc_datetime),
                component: e.component,
                community_id: e.community_id,
                initiator_type: e.initiator_type,
                initiator_key: e.initiator_key,
                command_id: type(e.command_id, Ecto.UUID),
                operation_ref: type(e.operation_ref, Ecto.UUID)
              }
            )

          query = if community, do: where(query, [e], e.community_id == ^community), else: query

          records =
            case repo().one(query) do
              nil ->
                []

              %{component: "command"} = event ->
                [Map.drop(event, [:component, :community_id])]

              event ->
                inputs =
                  repo().all(
                    from(i in "ticket_projection_inputs",
                      prefix: "monitor",
                      where:
                        i.event_id == type(^ref, Ecto.UUID) and
                          i.community_id == ^event.community_id,
                      select: %{change_id: i.change_id, ticket_id: type(i.ticket_id, Ecto.UUID)}
                    )
                  )

                Enum.map(
                  if(inputs == [], do: [%{change_id: nil, ticket_id: nil}], else: inputs),
                  &Map.merge(Map.take(event, [:event_id, :occurred_at]), &1)
                )
            end

          records = records |> Jason.encode!() |> Jason.decode!()

          {ref,
           %{
             "state" => if(records == [], do: "unknown", else: "known"),
             "records" => records,
             "detected" =>
               Map.take((metadata || %{})[ref] || %{}, ["detected_status", "operation_ref"])
           }}
        end)
      end

    Map.put(metadata || %{}, "outstanding", outstanding)
  end

  def down, do: raise("日志身份保存迁移必须通过备份恢复，不能删除已保存的未决事实")
end
