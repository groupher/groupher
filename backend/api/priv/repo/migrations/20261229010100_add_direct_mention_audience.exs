defmodule GroupherServer.Repo.Migrations.AddDirectMentionAudience do
  @moduledoc "首发提及原发生的私有社区边界与成员实例。"
  use Ecto.Migration

  def change do
    alter table(:direct_mention_proofs, prefix: "messaging") do
      add(:private_boundary, :bigint)
      add(:private_member_id, :bigint)
    end

    create(
      constraint(:direct_mention_proofs, :direct_mention_audience,
        prefix: "messaging",
        check: """
        (private_boundary IS NULL AND private_member_id IS NULL)
        OR (private_boundary IS NOT NULL AND private_boundary > 0
          AND (private_member_id IS NULL OR private_member_id >= 0))
        """
      )
    )
  end
end
