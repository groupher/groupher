defmodule GroupherServer.Repo.Migrations.KeepMetricEventsAfterBindingRemoval do
  use Ecto.Migration
  import Ecto.Query

  def up do
    change_scope_references(:delete_all, :nilify_all, true)
  end

  def down do
    detached =
      from(e in "analysis_metric_events",
        prefix: "cms",
        where: is_nil(e.binding_id) or is_nil(e.community_id)
      )

    # 旧版无法保存已解绑事件。未发布的末值必须先由新版聚合器消费。
    if repo().exists?(where(detached, [e], is_nil(e.aggregated_at) and not is_nil(e.total_after))) do
      raise "回退前须先用 Analysis 聚合所有已解绑事件的小时末值"
    end

    # 只清理按旧外键语义本已删除的事件，并让并发出现的待办触发 NOT NULL 检查。
    from(e in detached, where: not is_nil(e.aggregated_at) or is_nil(e.total_after))
    |> repo().delete_all()

    change_scope_references(:nilify_all, :delete_all, false)
  end

  defp change_scope_references(previous, next, nullable) do
    alter table(:analysis_metric_events, prefix: "cms") do
      modify(:binding_id, references(:article_bindings, prefix: "cms", on_delete: next),
        from: references(:article_bindings, prefix: "cms", on_delete: previous),
        null: nullable
      )

      modify(:community_id, references(:communities, prefix: "cms", on_delete: next),
        from: references(:communities, prefix: "cms", on_delete: previous),
        null: nullable
      )
    end
  end
end
