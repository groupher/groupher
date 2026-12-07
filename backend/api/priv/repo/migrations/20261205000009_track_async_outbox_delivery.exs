defmodule GroupherServer.Repo.Migrations.TrackAsyncOutboxDelivery do
  use Ecto.Migration

  def change do
    alter table(:outbox_events, prefix: "cms") do
      add(:preview_requested_at, :timestamptz)
      add(:projections_applied_at, :timestamptz)
      add(:wakeup_pending, :boolean, null: false, default: false)
    end

    create(
      index(:outbox_events, [:resource_id],
        prefix: "cms",
        where: "event = 'interaction.post_upvote_added' AND projections_applied_at IS NULL",
        name: :outbox_events_pending_post_upvote_index
      )
    )

    create(
      index(:outbox_events, [:available_at, :id],
        prefix: "cms",
        where: "wakeup_pending",
        name: :outbox_events_pending_wakeup_index
      )
    )
  end
end
