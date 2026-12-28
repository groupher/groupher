defmodule GroupherServer.Repo.Migrations.AddAdminRequestOriginalRecipients do
  @moduledoc "保存管理员请求的原收件人集合。"
  use Ecto.Migration

  def up do
    alter table(:community_admin_requests, prefix: "cms") do
      add(:original_recipient_ids, {:array, :bigint})
    end
  end

  def down do
    execute("LOCK TABLE cms.community_admin_requests IN ACCESS EXCLUSIVE MODE")

    execute("""
    DO $$
    BEGIN
      IF EXISTS (
        SELECT 1 FROM cms.community_admin_requests WHERE original_recipient_ids IS NOT NULL
      ) THEN
        RAISE EXCEPTION 'community admin requests contain original recipient evidence';
      END IF;
    END
    $$
    """)

    alter table(:community_admin_requests, prefix: "cms") do
      remove(:original_recipient_ids)
    end
  end
end
