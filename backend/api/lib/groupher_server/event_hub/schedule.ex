defmodule GroupherServer.EventHub.Schedule do
  @moduledoc """
  扫描普通事件与已登记工作，按角色返回有界唤醒集合。

      来源补扫 -> 到期工作 -> 角色与分区
  """

  import Ecto.Query

  alias GroupherServer.{EventHub, Repo}
  alias EventHub.{Batch, Handoff, Model}

  @max_roles 100

  @doc "补扫普通来源，交接已提交后才返回下游唤醒依据。"
  def sweep(registry) do
    with {:ok, {roles, _}} <- batch_sweep(registry), do: {:ok, roles}
  end

  @doc "仅在本轮已处理来源且仍有到期来源时请求后继，避免空扫或锁冲突自旋。"
  def batch_sweep(%{events: events}) when map_size(events) == 0, do: {:ok, {[], false}}

  def batch_sweep(registry) do
    with {:ok, result} <- Batch.dispatch(registry, 100),
         {:ok, more?} <- more_due(result) do
      listeners =
        for {key, listener} <- registry.listeners,
            listener.execution != :interaction,
            do: Atom.to_string(key)

      roles =
        for role <- due_roles(listeners) do
          {:ok, listener} = EventHub.Registry.listener(registry, role.listener)
          Map.put(role, :isolated, listener.isolated)
        end

      {:ok, {roles, more?}}
    end
  end

  defp more_due(%{dispatched: [], isolated: []}), do: {:ok, false}

  defp more_due(_) do
    with {:ok, ids} <- Handoff.due(1), do: {:ok, ids != []}
  end

  defp due_roles(listeners) do
    items =
      from(w in Model.WorkItem,
        where: w.listener_key in ^listeners,
        group_by: [w.listener_key, w.partition],
        select: %{listener: w.listener_key, partition: w.partition, oldest: min(w.inserted_at)}
      )

    targets =
      from(p in Model.Progress,
        where: p.listener_key in ^listeners and p.requested > p.applied,
        group_by: p.listener_key,
        select: %{listener: p.listener_key, partition: 0, oldest: min(p.oldest_pending_at)}
      )

    roles = union_all(due(items), ^due(targets))

    Repo.all(
      from(r in subquery(roles),
        order_by: [r.oldest, r.listener, r.partition],
        limit: @max_roles,
        select: %{listener: r.listener, partition: r.partition}
      )
    )
  end

  defp due(query) do
    from(w in query,
      where:
        (w.status == :pending and w.available_at <= fragment("statement_timestamp()")) or
          (w.status == :claimed and w.lease_until <= fragment("statement_timestamp()"))
    )
  end
end
