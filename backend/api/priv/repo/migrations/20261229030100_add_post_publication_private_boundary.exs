defmodule GroupherServer.Repo.Migrations.AddPostPublicationPrivateBoundary do
  @moduledoc "为首次发布及待审核选版保存原社区成员边界。"
  use Ecto.Migration

  def change do
    alter table(:post_publications, prefix: "cms") do
      add(:private_boundary, :bigint)
    end

    alter table(:pending_post_publications, prefix: "cms") do
      add(:private_boundary, :bigint)
    end

    create(
      constraint(:post_publications, :post_publications_private_boundary,
        prefix: "cms",
        check: "private_boundary IS NULL OR private_boundary > 0"
      )
    )

    create(
      constraint(:pending_post_publications, :pending_post_publications_private_boundary,
        prefix: "cms",
        check: "private_boundary IS NULL OR private_boundary > 0"
      )
    )
  end
end
