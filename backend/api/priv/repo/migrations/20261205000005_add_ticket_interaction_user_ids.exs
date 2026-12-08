defmodule GroupherServer.Repo.Migrations.AddTicketInteractionUserIds do
  use Ecto.Migration
  import Ecto.Query

  def up do
    alter table(:ticket_feedback_summaries, prefix: "cms") do
      add(:interaction_user_ids, :roaringbitmap64, null: false, default: "{}")
    end

    flush()

    users =
      from(m in "ticket_feedback_members",
        where: like(m.scope, "ticket:%"),
        group_by: [m.community_id, m.scope],
        select: %{
          community_id: m.community_id,
          scope: m.scope,
          ids: fragment("rb64_build_agg(?)", m.user_id)
        }
      )

    from(s in "ticket_feedback_summaries",
      join: u in subquery(users),
      on: u.scope == s.scope and u.community_id == s.community_id,
      update: [set: [interaction_user_ids: u.ids]]
    )
    |> repo().update_all([], prefix: "cms")

    from(m in "ticket_feedback_members", where: like(m.scope, "ticket:%"))
    |> repo().delete_all(prefix: "cms")
  end

  def down do
    # Restore derived Ticket rows from the same source memberships and paths
    # that the previous worker used, including interactions since the upgrade.
    rows =
      from(m in "ticket_feedback_members",
        join: p in "ticket_feedback_paths",
        on: p.post_id == m.source_post_id and p.community_id == m.community_id,
        inner_lateral_join: r in fragment("SELECT unnest(?) AS reason", m.reasons),
        on: true,
        group_by: [p.community_id, p.ticket_id, m.user_id, m.user_ref],
        select: %{
          community_id: p.community_id,
          scope: fragment("'ticket:' || ?::text", p.ticket_id),
          user_id: m.user_id,
          user_ref: m.user_ref,
          source_count: count(m.source_post_id, :distinct),
          reasons: fragment("array_agg(DISTINCT ? ORDER BY ?)", r.reason, r.reason)
        }
      )

    repo().insert_all("ticket_feedback_members", rows, prefix: "cms", timeout: :infinity)

    alter table(:ticket_feedback_summaries, prefix: "cms") do
      remove(:interaction_user_ids)
    end
  end
end
