defmodule GroupherServer.Analysis.MetricArchive do
  @moduledoc """
  将待清理小时的动作次数归并到 UTC 日，调动绑定时同步迁移小时与日数据。

      已锁小时行 -> 同事务归档/删除 -> 天、周、月、年查询
  """
  import Ecto.Query
  alias GroupherServer.{Analysis, Repo}
  alias Analysis.Model.{ArticleDailyMetric, ArticleHourlyMetric}

  @dimensions [
    :community_id,
    :binding_id,
    :article_type,
    :article_id,
    :bucket_started_at,
    :metric,
    :actor_type,
    :is_authenticated,
    :policy_version,
    :emotion
  ]

  @doc "共享动作聚合锁，确保绑定合并的分项转移与新入账处于同一串行边界。"
  def lock_aggregation! do
    Repo.query!("SELECT pg_advisory_xact_lock_shared(2026101110001)")
    {:ok, :pass}
  end

  @doc "绑定写事务在更新绑定行前锁定动作归属范围。"
  def lock_binding_changes! do
    Repo.query!("SELECT pg_advisory_xact_lock(2026101110001)")
    {:ok, :pass}
  end

  @doc "小时和日表共用的唯一维度。"
  def dimensions, do: @dimensions

  @doc "长期结果保留五年，应用 UTC 日历。"
  def cutoff(now), do: DateTime.shift(now, year: -5)

  @doc "归档即将删除的小时行，由同一个清理事务调用。"
  def archive!(rows, now) do
    earliest = cutoff(now)

    rows
    |> Enum.filter(&(not DateTime.before?(DateTime.add(&1.bucket_started_at, 1, :day), earliest)))
    |> Enum.group_by(fn row ->
      row
      |> Map.take(@dimensions)
      |> Map.put(:bucket_started_at, Helper.Datetime.beginning_of_day(row.bucket_started_at))
    end)
    |> Enum.map(fn {key, hours} ->
      Map.merge(key, %{value: Enum.sum_by(hours, & &1.value), inserted_at: now, updated_at: now})
    end)
    |> Enum.sort_by(&Map.take(&1, @dimensions))
    |> then(
      &Repo.insert_all(ArticleDailyMetric, &1,
        conflict_target: @dimensions,
        on_conflict: sum_conflict(ArticleDailyMetric)
      )
    )
  end

  @doc "检查是否还有可清理的动作日合计，包括其他事务暂时锁住的行。"
  def expired?(now), do: Repo.exists?(expired_rows(now))

  defp expired_rows(now) do
    earliest = Helper.Datetime.beginning_of_day(cutoff(now))
    from(row in ArticleDailyMetric, where: row.bucket_started_at < ^earliest)
  end

  @doc "分批清理超过五年保留期的动作日合计。"
  def prune!(now, limit) do
    ids =
      Repo.all(
        from(r in expired_rows(now),
          limit: ^limit,
          order_by: r.bucket_started_at,
          select: r.id,
          lock: "FOR UPDATE SKIP LOCKED"
        )
      )

    {count, _} = Repo.delete_all(from(r in ArticleDailyMetric, where: r.id in ^ids))
    count
  end

  @doc "将绑定的两级动作统计移到目标社区。"
  def reassign_binding!(binding_id, community_id) do
    for schema <- [ArticleHourlyMetric, ArticleDailyMetric] do
      Repo.update_all(from(r in schema, where: r.binding_id == ^binding_id),
        set: [community_id: community_id]
      )
    end

    {:ok, :pass}
  end

  @doc "在调用方的绑定事务内累加目标绑定，再移除源绑定的小时、日结果。"
  def merge_binding!(source_id, destination_id, community_id) do
    for schema <- [ArticleHourlyMetric, ArticleDailyMetric] do
      source = from(r in schema, where: r.binding_id == ^source_id)

      rows =
        from(r in source,
          select: %{
            community_id: type(^community_id, :id),
            binding_id: type(^destination_id, :id),
            article_type: r.article_type,
            article_id: r.article_id,
            bucket_started_at: r.bucket_started_at,
            metric: r.metric,
            actor_type: r.actor_type,
            is_authenticated: r.is_authenticated,
            policy_version: r.policy_version,
            emotion: r.emotion,
            value: r.value,
            inserted_at: r.inserted_at,
            updated_at: r.updated_at
          }
        )

      Repo.insert_all(schema, rows,
        on_conflict: sum_conflict(schema),
        conflict_target: @dimensions
      )

      Repo.delete_all(source)
    end

    {:ok, :pass}
  end

  defp sum_conflict(schema) do
    from(r in schema,
      update: [
        set: [
          value: r.value + fragment("EXCLUDED.value"),
          inserted_at: fragment("LEAST(?, EXCLUDED.inserted_at)", r.inserted_at),
          updated_at: fragment("GREATEST(?, EXCLUDED.updated_at)", r.updated_at)
        ]
      ]
    )
  end

  @doc "取迁移时尚有小时记录的覆盖起点，以及开始记录表情类型的时点。"
  def coverage do
    Repo.one!(
      from(c in "article_metric_coverage",
        prefix: "cms",
        where: c.id == 1,
        select: %{
          archive_from: type(c.archive_from, :utc_datetime),
          emotion_from: type(c.emotion_from, :utc_datetime)
        }
      )
    )
  end
end
