defmodule GroupherServer.Repo.Migrations.CreatePrivateCommunityMembers do
  @moduledoc "私有社区的连续成员实例与授权边界。"
  use Ecto.Migration

  def change do
    create table(:private_communities, prefix: "cms", primary_key: false) do
      add(:community_id, references(:communities, prefix: "cms", type: :bigint),
        primary_key: true
      )

      add(:boundary, :bigint, null: false)
      add(:operation_ref, :uuid, null: false)
    end

    create table(:private_community_members, prefix: "cms") do
      add(
        :community_id,
        references(:private_communities, prefix: "cms", column: :community_id, type: :bigint),
        null: false
      )

      add(:user_id, :bigint, null: false)
      add(:opened_boundary, :bigint, null: false)
      add(:closed_boundary, :bigint)
      add(:opened_operation_ref, :uuid, null: false)
      add(:closed_operation_ref, :uuid)
    end

    create(
      unique_index(:private_community_members, [:community_id, :user_id],
        prefix: "cms",
        where: "closed_boundary IS NULL",
        name: :private_community_active_member
      )
    )

    create(
      constraint(:private_community_members, :private_community_member_interval,
        prefix: "cms",
        check: """
        opened_boundary > 0 AND
        ((closed_boundary IS NULL AND closed_operation_ref IS NULL) OR
         (closed_boundary > opened_boundary AND closed_operation_ref IS NOT NULL))
        """
      )
    )
  end
end
