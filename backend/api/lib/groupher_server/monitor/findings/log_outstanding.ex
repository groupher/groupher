defmodule GroupherServer.Monitor.Findings.LogOutstanding do
  @moduledoc """
  保存尚需核验的日志事实身份；原始证据留存与当前判断分开。

      已发布身份 / 窗口前基线 -> 当前未决事实 -> 新候选与固定证据成员
  """
  import Ecto.Query
  alias GroupherServer.{Monitor, Repo}
  alias Monitor.Findings.Model.{Finding, DetectorState}

  def read(window, detector) do
    state =
      Repo.one(
        from(s in DetectorState,
          where:
            s.environment == ^window.environment and s.scope_key == ^window.scope_key and
              s.detector == ^detector
        )
      )

    if state && state.baseline_until == window.until do
      Enum.reduce(state.group_baseline, %{}, fn {_, group}, acc ->
        snapshot = group["snapshot"] || %{}
        merge(acc, snapshot["evidence_metadata"], group["active"] == false)
      end)
    else
      Repo.all(
        from(f in Finding,
          where:
            f.environment == ^window.environment and f.scope_key == ^window.scope_key and
              f.detector == ^detector
        )
      )
      |> Enum.reduce(%{}, fn f, acc ->
        inactive =
          state &&
            get_in(state.group_state, [Monitor.Findings.Lifecycle.group_key(f), "active"]) ==
              false

        merge(acc, f.evidence_metadata, inactive || f.evaluation_status == "recovered")
      end)
    end
  end

  defp merge(acc, _, true), do: acc

  defp merge(acc, metadata, false) do
    case metadata && metadata["outstanding"] do
      value when is_map(value) -> Map.merge(acc, value)
      _ -> Map.put(acc, "invalid-contract", %{"state" => "unknown", "records" => []})
    end
  end

  def encode(events, metadata \\ %{}) do
    events
    |> Enum.group_by(& &1.event_id)
    |> Map.new(fn {ref, rows} ->
      records =
        Enum.map(rows, fn row ->
          row
          |> Map.take([
            :event_id,
            :occurred_at,
            :initiator_type,
            :initiator_key,
            :command_id,
            :operation_ref,
            :change_id,
            :ticket_id
          ])
          |> Jason.encode!()
          |> Jason.decode!()
        end)

      {ref,
       %{
         "state" => "known",
         "records" => records,
         "detected" => Map.take(metadata[ref] || %{}, ["detected_status", "operation_ref"])
       }}
    end)
  end

  def supplement(events, saved) do
    present = MapSet.new(events, & &1.event_id)

    extra =
      saved
      |> Enum.reject(fn {ref, _} -> MapSet.member?(present, ref) end)
      |> Enum.flat_map(fn {_, value} -> Enum.map(value["records"] || [], &restore/1) end)

    events ++ extra
  end

  defp restore(record) do
    Map.new(record, fn {key, value} ->
      atom = String.to_existing_atom(key)
      value = if key == "occurred_at", do: DateTime.from_iso8601(value) |> elem(1), else: value
      {atom, value}
    end)
  end

  def retain_unknown(candidate, missing) do
    outstanding = candidate.evidence_metadata["outstanding"] || %{}

    unknown =
      Map.new(
        missing,
        &{&1,
         %{
           "state" => "unknown",
           "records" => [],
           "detected" =>
             Map.take(candidate.evidence_metadata[&1] || %{}, ["detected_status", "operation_ref"])
         }}
      )

    %{
      candidate
      | evidence_refs:
          Enum.uniq(
            candidate.evidence_refs ++ Enum.filter(missing, &match?({:ok, _}, Ecto.UUID.cast(&1)))
          ),
        evidence_metadata:
          Map.put(candidate.evidence_metadata, "outstanding", Map.merge(unknown, outstanding))
    }
  end
end
