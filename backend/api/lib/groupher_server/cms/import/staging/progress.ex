defmodule GroupherServer.CMS.Import.Staging.Progress do
  @moduledoc """
  只按本批新落库条目推进单元和任务计数。

      本批新增条目 -> 汇总单元计数 -> 更新任务进度
  """

  @fields ~w(total pending ready skipped failed)

  def current(progress, unit_id) do
    with %{"units" => units, "bodies" => totals} <- progress,
         true <- is_map(units),
         %{} = counts <- units[unit_id],
         true <- valid?(counts) and valid?(totals) do
      {:ok, counts}
    else
      _ -> {:error, :import_intent_conflict}
    end
  end

  def advance(progress, unit_id, rows) do
    with {:ok, counts} <- current(progress, unit_id),
         unit = increment(counts, rows),
         totals = increment(progress["bodies"], rows),
         true <- valid?(unit) and valid?(totals) do
      units = Map.put(progress["units"], unit_id, unit)
      {:ok, %{progress | "units" => units, "bodies" => totals}}
    else
      _ -> {:error, :import_intent_conflict}
    end
  end

  defp increment(counts, rows) do
    Enum.reduce(rows, counts, fn row, acc ->
      acc
      |> Map.update!("pending", &(&1 - 1))
      |> Map.update!(Atom.to_string(row.outcome.status), &(&1 + 1))
    end)
  end

  defp valid?(counts) when is_map(counts) do
    Enum.all?(@fields, &(is_integer(counts[&1]) and counts[&1] >= 0)) and
      counts["total"] ==
        counts["pending"] + counts["ready"] + counts["skipped"] + counts["failed"]
  end

  defp valid?(_), do: false
end
