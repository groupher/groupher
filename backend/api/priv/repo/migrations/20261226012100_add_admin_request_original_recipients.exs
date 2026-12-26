defmodule GroupherServer.Repo.Migrations.AddAdminRequestOriginalRecipients do
  use Ecto.Migration

  def change do
    alter table(:community_admin_requests, prefix: "cms") do
      add(:original_recipient_ids, {:array, :bigint})
    end
  end
end
