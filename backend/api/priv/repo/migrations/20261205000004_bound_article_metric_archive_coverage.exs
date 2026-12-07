defmodule GroupherServer.Repo.Migrations.BoundArticleMetricArchiveCoverage do
  use Ecto.Migration
  import Ecto.Query, only: [from: 2]

  # 绑定切换时曾清空旧指标，长期统计不能把这段已丢失的历史解释成零。
  def up do
    cutover =
      repo().one!(
        from(m in "schema_migrations",
          where: m.version == 20_261_012_101_000,
          select: type(m.inserted_at, :utc_datetime)
        )
      )

    repo().update_all(
      from(c in "article_metric_coverage", prefix: "cms", where: c.archive_from < ^cutover),
      set: [archive_from: cutover]
    )
  end

  def down do
    # 回滚应用代码仍应保留真实的历史覆盖边界。
    :ok
  end
end
