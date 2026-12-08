defmodule GroupherServer.Repo.Migrations.RefreshSignatureOnlyTicketUsers do
  use Ecto.Migration
  import Ecto.Query

  def up do
    # Old source rows could include the byline, even when the author never
    # interacted. Keep affected cards pending until the ordinary worker checks
    # each such account against current facts. A migration may run without Oban
    # started, so persist the job and its wakeup in the migration transaction.
    authors =
      from(m in "ticket_feedback_members",
        join: p in "ticket_feedback_paths",
        on: p.community_id == m.community_id and p.post_id == m.source_post_id,
        where: "author" in m.reasons,
        group_by: [m.community_id, m.source_post_id, m.user_id],
        select: %{
          community_id: m.community_id,
          post_id: m.source_post_id,
          user_id: m.user_id,
          ticket_ids: fragment("array_agg(?)", p.ticket_id)
        }
      )

    jobs_prefix = Application.fetch_env!(:groupher_server, Oban) |> Keyword.get(:prefix, "public")
    now = DateTime.utc_now(:second)

    authors
    |> repo().all(prefix: "cms")
    |> Enum.group_by(&{&1.community_id, &1.post_id})
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.each(fn {{community_id, key}, rows} ->
      changes = Enum.map(rows, &Map.merge(&1, %{failed: false, inserted_at: now}))

      {_, [%{id: first} | _]} =
        repo().insert_all("ticket_feedback_changes", changes, prefix: "cms", returning: [:id])

      {inserted, _} =
        repo().insert_all(
          "ticket_feedback_wakeups",
          [%{community_id: community_id, post_id: key, change_id: first}],
          prefix: "cms",
          on_conflict: :nothing
        )

      if inserted == 1 do
        %{community_id: community_id, change_id: first}
        |> GroupherServer.Jobs.TicketFeedback.new()
        |> repo().insert!(prefix: jobs_prefix)
      end
    end)
  end

  # Wakeups still reflect real source facts and can be consumed by either worker.
  def down, do: :ok
end
