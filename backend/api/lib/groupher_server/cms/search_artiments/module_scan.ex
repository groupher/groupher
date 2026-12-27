defmodule GroupherServer.CMS.SearchArtiments.ModuleScan do
  @moduledoc """
  在领取事务中按社区原绑定分批复核当前模块变化。

      站点事件 -> 有界实例页 -> 来源锁 -> 绑定修订与待投影事件
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo, EventHub}
  alias CMS.Articles.{BindingInstances, MutationLock}
  alias CMS.Model.{Article, ArticleBinding, BindingInstance, CommunityDashboard}
  alias CMS.SearchArtiments.{SourceEvents, SourceJoint}

  @size 50

  @doc "最新模块状态已替代旧事件时停止旧页，最新事件负责完整范围。"
  def run(%{payload: payload, meta: meta} = event) do
    with true <- payload.operation_ref == meta.operation_ref,
         true <- payload.after_scope == meta.suboperation_ref,
         {:ok, rows} <- scan(payload),
         {:ok, _} <- continue(event, rows) do
      {:ok, :completed}
    else
      false -> {:error, {:failed, :invalid_scope}}
      {:error, _} -> {:error, {:retry, :search_source_unavailable}}
    end
  end

  defp scan(payload) do
    after_scope = String.to_integer(payload.after_scope)

    rows =
      Repo.all(
        from(i in BindingInstance,
          join: a in Article,
          on: a.id == i.article_id,
          where: i.community_id == ^payload.community_id and i.id > ^after_scope,
          where: a.thread == :post and is_nil(i.closed_at),
          order_by: i.id,
          limit: @size
        )
      )

    pairs = Enum.map(rows, &{&1.article_id, &1.community_id})
    physical = Enum.map(rows, & &1.physical_binding_id)

    with {:ok, :pass} <- MutationLock.admit_pairs(pairs),
         %CommunityDashboard{} = dashboard <-
           Repo.one(
             from(d in CommunityDashboard,
               where: d.community_id == ^payload.community_id,
               lock: "FOR SHARE"
             )
           ),
         current = CMS.Communities.Enable.thread?(%{dashboard: dashboard}, :post) == {:ok, :post},
         true <- current == payload.enabled,
         bindings = Repo.all(from(b in ArticleBinding, where: b.id in ^physical)),
         {:ok, active} <- BindingInstances.resolve_active_scopes_in_transaction(bindings),
         {:ok, :verified} <- verify(active, rows),
         {:ok, _} <- register(rows, payload.operation_ref) do
      {:ok, rows}
    else
      false -> {:ok, []}
      nil -> {:error, :missing_dashboard}
      error -> error
    end
  end

  defp verify(active, rows) do
    if MapSet.new(active) == MapSet.new(rows) do
      {:ok, :verified}
    else
      {:error, :scope_mismatch}
    end
  end

  defp register([], _), do: {:ok, :empty}
  defp register(rows, operation), do: SourceJoint.recheck_module(rows, operation)

  defp continue(event, rows) when length(rows) == @size do
    cursor = Integer.to_string(List.last(rows).id)
    payload = %{event.payload | after_scope: cursor}

    meta = %EventHub.Meta{
      operation_ref: event.meta.operation_ref,
      occurred_at: event.meta.occurred_at,
      causation_id: event.id,
      suboperation_ref: cursor
    }

    EventHub.persist(SourceEvents.registry!(), :post_search_module, 1, payload, meta)
  end

  defp continue(_, _), do: {:ok, :done}
end
