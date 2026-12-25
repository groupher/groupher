defmodule GroupherServer.CMS.Outbox.InteractionRetention do
  @moduledoc """
  有界清理已完成并超出配置恢复窗口的可靠互动载荷及待办。恢复与身份去重尚未闭合的来源保留。

      Recovery window -> terminal coverage -> bounded payload cleanup
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}

  alias CMS.Interactions.Model.{
    CollectCredit,
    ConsumerProgress,
    ConsumerTodo,
    InteractionEvent,
    Publication,
    StatsPublicationFence
  }

  alias CMS.Model.CommandReceipt
  alias CMS.Tickets.Model.InteractionIntent

  @doc "只有配置有效恢复窗口后才安排自动清理。"
  def enabled? do
    seconds = Application.get_env(:groupher_server, :interaction_retention_seconds)
    is_integer(seconds) and seconds > 0
  end

  @doc "未配置留存期限时保持全部可靠载荷。"
  def prune(now, limit \\ 100) when is_integer(limit) and limit in 1..500 do
    case Application.get_env(:groupher_server, :interaction_retention_seconds) do
      seconds when is_integer(seconds) and seconds > 0 ->
        prune_batch(DateTime.add(now, -seconds, :second), now, limit)

      _ ->
        {:ok, %{events: 0, todos: 0, publications: 0, enabled: false}}
    end
  end

  defp prune_batch(cutoff, now, limit) do
    Repo.transact_result(fn ->
      ids =
        Repo.all(
          from(e in candidates(cutoff, now),
            order_by: [e.inserted_at, e.id],
            limit: ^limit,
            lock: "FOR UPDATE SKIP LOCKED",
            select: e.id
          )
        )

      # A terminal Todo cannot be claimed or manually requeued. Recheck the
      # exact terminal work and downstream coverage before releasing payloads.
      ids = Repo.all(from(e in candidates(cutoff, now), where: e.id in ^ids, select: e.id))
      {todos, _} = Repo.delete_all(from(t in ConsumerTodo, where: t.event_id in ^ids))
      {events, _} = Repo.delete_all(from(e in InteractionEvent, where: e.id in ^ids))
      publications = prune_publications(cutoff, limit)
      {:ok, %{events: events, todos: todos, publications: publications, enabled: true}}
    end)
  end

  defp prune_publications(cutoff, limit) do
    newer =
      from(f in StatsPublicationFence,
        where:
          f.target_type == parent_as(:publication).target_type and
            f.target_ref == parent_as(:publication).target_ref and
            f.type == parent_as(:publication).type and
            f.emotion == parent_as(:publication).emotion and
            f.latest_revision > parent_as(:publication).revision,
        select: 1
      )

    ids =
      Repo.all(
        from(p in Publication,
          as: :publication,
          where: p.published_at < ^cutoff and exists(subquery(newer)),
          where:
            fragment(
              "NOT EXISTS (SELECT 1 FROM unnest(?) AS refs(id) JOIN cms.interaction_events e ON e.id = refs.id)",
              p.event_refs
            ),
          order_by: [p.published_at, p.id],
          limit: ^limit,
          select: p.id,
          lock: "FOR UPDATE SKIP LOCKED"
        )
      )

    {count, _} = Repo.delete_all(from(p in Publication, where: p.id in ^ids))
    count
  end

  defp candidates(cutoff, now) do
    todo = from(t in ConsumerTodo, where: t.event_id == parent_as(:source).id, select: 1)

    pending =
      from(t in ConsumerTodo,
        where:
          t.event_id == parent_as(:source).id and
            (t.status not in [:done, :terminated] or is_nil(t.completed_at) or
               t.completed_at >= ^cutoff),
        select: 1
      )

    progress =
      from(p in ConsumerProgress,
        where:
          p.target_ref == parent_as(:source).stable_target_ref and
            p.target_type == type(parent_as(:source).target_type, :string) and
            (p.requested > p.applied or p.status in [:claimed, :failed]),
        select: 1
      )

    receipt =
      from(r in CommandReceipt,
        where:
          r.operation_ref == parent_as(:source).operation_ref and
            (is_nil(r.identity_expires_at) or r.identity_expires_at > ^now),
        select: 1
      )

    feedback =
      from(i in InteractionIntent,
        where:
          i.operation_ref == parent_as(:source).operation_ref or
            i.post_id == parent_as(:source).article_ref,
        select: 1
      )

    completed_collect =
      from(c in CollectCredit,
        where: c.fact_ref == parent_as(:source).fact_ref and c.removed,
        select: 1
      )

    from(e in InteractionEvent,
      as: :source,
      where: e.inserted_at < ^cutoff and not e.wakeup_pending,
      where: exists(subquery(todo)) and not exists(subquery(pending)),
      where:
        not exists(subquery(progress)) and not exists(subquery(receipt)) and
          not exists(subquery(feedback)),
      # A late collect removal still needs the original add's frozen beneficiary.
      where: e.type != :collect or e.action != :add or exists(subquery(completed_collect))
    )
  end
end
