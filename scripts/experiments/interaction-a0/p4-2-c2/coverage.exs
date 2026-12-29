defmodule InteractionA0.P42C2.Coverage do
  @moduledoc "将一次成功集合提交的多个独立发布凭证投影到 C1 离线关联接口。"
  alias InteractionA0.P42Publication.Coverage

  def correlate(rows, identities) do
    rows
    |> Enum.flat_map(fn
      %{role: :stats_batch, payload: %{publications: publications}} = row ->
        Enum.map(publications, &%{row | role: :stats, payload: &1})

      row ->
        [row]
    end)
    |> Coverage.correlate(identities)
    |> Enum.map(&check_identity/1)
  end

  # The event-to-target binding must agree across all three committed proofs.
  defp check_identity(%{identity: %{article: article}} = row) do
    expected = Ecto.UUID.dump!(article)

    dispatch_targets =
      if row.dispatch do
        for {event, target, _} <- row.dispatch.payload.events, event == row.event, do: target
      else
        []
      end

    targets =
      dispatch_targets ++
        for publication <- [row.stats, row.preview],
            publication != nil,
            do: publication.payload.article

    mismatch = Enum.any?(targets, &(&1 != expected))
    row = Map.put(row, :mismatched_target, mismatch)
    if mismatch, do: %{row | outcome: :unresolved}, else: row
  end

  defp check_identity(row), do: Map.put(row, :mismatched_target, nil)
end
