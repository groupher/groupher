defmodule GroupherServer.Repo.Migrations.BindSubsMatchPrivateMembers do
  @moduledoc "原发生的成员实例与私有边界只能同时存在。"
  use Ecto.Migration

  def change do
    alter table(:matches, prefix: "subs") do
      add(:member_id, references(:private_community_members, prefix: "cms", type: :bigint))
      add(:private_boundary, :bigint)
    end

    create(
      constraint(:matches, :subs_match_private_membership,
        prefix: "subs",
        check: """
        (member_id IS NULL AND private_boundary IS NULL) OR
        (member_id IS NOT NULL AND private_boundary IS NOT NULL AND private_boundary > 0)
        """
      )
    )

    create(
      index(:matches, [:member_id, :match_ref], prefix: "subs", where: "member_id IS NOT NULL")
    )
  end
end
