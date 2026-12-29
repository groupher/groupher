defmodule GroupherServer.CMS.Widgets.Moderation do
  @moduledoc """
  Applies the latest per-item moderation decision across versions of a Widget submission.

  管理员移除或恢复 -> Moderation -> 当前条目状态与审计记录
  """
  import Ecto.Query
  alias GroupherServer.CMS
  alias CMS.Model.WidgetItemDecision

  # Resolve the last decision for the logical item, including after a new Post snapshot.
  def with_decision(rows, type, mode) do
    latest =
      from(d in WidgetItemDecision,
        where: d.item_type == ^type,
        order_by: [desc: d.id],
        limit: 1,
        select: %{removed: d.removed}
      )

    latest =
      case type do
        :annotation ->
          where(
            latest,
            [d],
            d.submission_id == parent_as(:submission).id and
              d.item_key == parent_as(:annotation).item_key
          )

        :attachment ->
          where(
            latest,
            [d],
            d.submission_id == parent_as(:attachment).submission_id and
              d.item_key == fragment("?::text", parent_as(:attachment).position)
          )
      end

    rows = from(r in rows, left_lateral_join: d in subquery(latest), as: :decision, on: true)

    if mode == :management do
      rows
    else
      where(rows, [decision: d], not coalesce(d.removed, false))
    end
  end
end
