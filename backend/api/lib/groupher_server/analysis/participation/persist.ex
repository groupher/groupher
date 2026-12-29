defmodule GroupherServer.Analysis.Participation.Persist do
  @moduledoc """
  为互动账号分配单篇随机统计标识。事件消费事务按小时去重并更新公开累计人数。

      事件批次 -> 小时去重、有效事实索引 -> 首次参与账号计入累计人数
  """
  import Ecto.Query
  alias GroupherServer.{Analysis, CMS, Repo}

  alias Analysis.Model.{
    ArticleParticipant,
    ArticleParticipationFact,
    ArticleParticipationHour,
    ArticleParticipationSummary,
    MetricEvent
  }

  alias CMS.Model.Article
  alias Helper.Datetime

  @methods %{upvote_added: :upvote, emotion_added: :emotion, comment_created: :comment}
  @dimension [:article_id, :binding_id, :hour, :method, :emotion, :participant_key]

  @doc "同篇并发首次互动由唯一键裁决，以实际落库的随机标识为准。"
  def participant_key(article_id, user_id) when is_integer(user_id) do
    query =
      from(p in ArticleParticipant,
        where: p.article_id == ^article_id and p.user_id == ^user_id,
        select: p.id
      )

    case Repo.one(query) do
      nil ->
        key = Ecto.UUID.generate()

        row = %{
          id: key,
          listing_ref: Ecto.UUID.generate(),
          article_id: article_id,
          user_id: user_id,
          counted: false
        }

        case Repo.insert_all(ArticleParticipant, [row],
               on_conflict: :nothing,
               conflict_target: [:article_id, :user_id]
             ) do
          {1, _} -> {:ok, key}
          {0, _} -> {:ok, Repo.one!(query)}
        end

      key ->
        {:ok, key}
    end
  end

  @doc "消费有身份的新增互动，撤回事件保留原来已经发生的参与。"
  def aggregate!(events) do
    events
    |> Enum.filter(&(Map.has_key?(@methods, &1.metric) and not is_nil(&1.participant_key)))
    |> record_interactions!()
  end

  defp record_interactions!([]), do: {:ok, :pass}

  defp record_interactions!(interactions) do
    hours =
      Enum.map(interactions, &dimension/1)
      |> Enum.uniq()
      |> Enum.sort_by(&Map.take(&1, @dimension))

    Repo.insert_all(ArticleParticipationHour, hours, on_conflict: :nothing)

    links =
      for event <- interactions,
          not is_nil(event.user_id) and not is_nil(event.fact_id),
          do: Map.put(dimension(event), :fact_id, event.fact_id)

    Repo.insert_all(ArticleParticipationFact, links, on_conflict: :nothing)

    keys = Enum.map(hours, & &1.participant_key) |> Enum.uniq()

    # 按账号标识定序获取锁。不同绑定或小时同时首次参与时，公开人数只增加一次。
    locked =
      from(p in ArticleParticipant,
        where: p.id in ^keys and not p.counted,
        order_by: p.id,
        lock: "FOR UPDATE",
        select: p.id
      )

    {_, counted} =
      Repo.update_all(
        from(p in ArticleParticipant,
          where: p.id in subquery(locked) and not p.counted,
          select: p.article_id
        ),
        set: [counted: true]
      )

    increments =
      counted
      |> Enum.frequencies()
      |> Enum.map(fn {article_id, count} -> %{article_id: article_id, count: count} end)

    if increments != [] do
      rows =
        from(v in values(increments, %{article_id: Ecto.UUID, count: :integer}),
          join: a in Article,
          on: a.id == v.article_id,
          order_by: a.id,
          select: %{article_id: a.id, count: v.count, coverage_from: a.inserted_at}
        )

      conflict =
        from(s in ArticleParticipationSummary,
          update: [set: [count: s.count + fragment("EXCLUDED.count")]]
        )

      Repo.insert_all(ArticleParticipationSummary, rows,
        conflict_target: [:article_id],
        on_conflict: conflict
      )
    end

    {:ok, :pass}
  end

  defp dimension(event) do
    hour = DateTime.from_unix!(div(DateTime.to_unix(event.occurred_at), 3600) * 3600)

    %{
      article_id: event.article_id,
      binding_id: event.binding_id,
      hour: hour,
      method: Map.fetch!(@methods, event.metric),
      emotion: event.emotion || "",
      participant_key: event.participant_key
    }
  end

  @doc "参与者跨绑定合并时，重新按目标绑定和小时去重。"
  def merge_binding(source, destination) do
    old = from(h in ArticleParticipationHour, where: h.binding_id == ^source)

    target =
      from(h in old,
        select: %{
          article_id: h.article_id,
          binding_id: type(^destination, :integer),
          hour: h.hour,
          method: h.method,
          emotion: h.emotion,
          participant_key: h.participant_key
        }
      )

    Repo.insert_all(ArticleParticipationHour, target, on_conflict: :nothing)
    Repo.delete_all(old)

    Repo.update_all(from(f in ArticleParticipationFact, where: f.binding_id == ^source),
      set: [binding_id: destination]
    )

    {:ok, :pass}
  end

  @doc "由账号注销流程在停止新互动后调用。已入队的事件仍可按匿名标识聚合。"
  def detach_account(user_id) when is_integer(user_id) do
    Repo.transact_result(fn ->
      identities = from(p in ArticleParticipant, where: p.user_id == ^user_id)

      with {:ok, :detached} <- CMS.detach_interaction_identity(user_id),
           {:ok, :pass} <- Analysis.Aggregator.CommentEvents.detach_account(user_id) do
        Repo.update_all(from(e in MetricEvent, where: e.user_id == ^user_id),
          set: [user_id: nil, fact_id: nil]
        )

        Repo.delete_all(
          from(f in ArticleParticipationFact,
            where: f.participant_key in subquery(select(identities, [p], p.id))
          )
        )

        Repo.update_all(identities,
          set: [user_id: nil, listing_ref: nil, detached_at: DateTime.utc_now(:second)]
        )

        {:ok, :pass}
      end
    end)
  end

  @doc "检查是否还有超出保留期的参与记录，包括其他事务暂时锁住的行。"
  def expired?(now), do: Enum.any?(expired_queries(now), &Repo.exists?/1)

  defp expired_queries(now) do
    cutoff = Datetime.shift(now, years: -5)

    [
      from(h in ArticleParticipationHour, where: h.hour < ^cutoff),
      from(f in ArticleParticipationFact, where: f.hour < ^cutoff),
      from(p in ArticleParticipant, where: not is_nil(p.detached_at) and p.detached_at < ^cutoff)
    ]
  end

  @doc "独立清理五年窗口以外的明细。公开累计只保留数量。"
  def prune!(now, limit) do
    expired_queries(now)
    |> Enum.map(fn query ->
      expired =
        from(row in query,
          order_by: row.id,
          select: row.id,
          limit: ^limit,
          lock: "FOR UPDATE SKIP LOCKED"
        )

      {count, _} = Repo.delete_all(from(row in query, where: row.id in subquery(expired)))
      count
    end)
    |> Enum.max()
  end
end
