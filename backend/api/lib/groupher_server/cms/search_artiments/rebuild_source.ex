defmodule GroupherServer.CMS.SearchArtiments.RebuildSource do
  @moduledoc """
  停机维护使用的来源。以绑定实例为游标，活动实例重取公开选版，
  关闭实例仅生成终局凭据，且不依赖已删除的物理行。

      绑定实例 -> 活动选版或关闭历史 -> 来源修订 -> 重建批次
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo, Search}
  alias CMS.Model.{ArticleBinding, BindingInstance, SearchRevisionHead}
  alias CMS.SearchArtiments.{Documents, RevisionHistory, RevisionProjection}

  @doc false
  def search_rebuild_scopes(after_id, size) when size in 1..100 do
    if Repo.in_transaction?() do
      {:ok,
       Repo.all(
         from(i in BindingInstance,
           left_join: h in SearchRevisionHead,
           on: h.target_type == :binding and h.scope_ref == i.id,
           where: i.id > ^after_id,
           order_by: i.id,
           limit: ^size,
           select: {i, h.thread}
         )
       )}
    else
      {:error, :transaction_required}
    end
  end

  @doc false
  def search_rebuild_batch({%BindingInstance{} = instance, thread}, after_key, size)
      when thread in [:post, :blog, :changelog, :doc] and size in 1..100 do
    if Repo.in_transaction?() do
      scan(instance, thread, %{scope_ref: instance.id, after: after_key, limit: size})
    else
      {:error, :transaction_required}
    end
  end

  def search_rebuild_batch(_, _, _), do: {:error, :missing_binding_revision}

  defp scan(%{closed_at: nil} = instance, thread, page) do
    ctx = context(instance, thread)

    with {:ok, :verified} <- verify_physical_binding(instance),
         {:ok, keys} <- Documents.scan_keys(page, ctx),
         {:ok, rows} <-
           project(keys, &RevisionProjection.rebuild_current_in_transaction(&1, ctx)) do
      {:ok, {keys, rows}}
    end
  end

  defp scan(instance, thread, page) do
    with {:ok, keys} <-
           RevisionHistory.scan_closed_in_transaction(page, context(instance, thread)),
         {:ok, rows} <- project(keys, &RevisionProjection.closed_in_transaction/1) do
      {:ok, {keys, rows}}
    end
  end

  defp verify_physical_binding(instance) do
    query =
      from(b in ArticleBinding,
        where:
          b.id == ^instance.physical_binding_id and b.article_id == ^instance.article_id and
            b.community_id == ^instance.community_id
      )

    if Repo.exists?(query), do: {:ok, :verified}, else: {:error, :scope_mismatch}
  end

  defp context(instance, thread) do
    scope = Map.take(instance, [:physical_binding_id, :community_ref, :article_id])

    %Search.Ctx{
      registry: %{},
      entry: :index,
      purpose: :index,
      actor: nil,
      communities: [instance.community_ref],
      index_scopes: %{instance.id => Map.put(scope, :thread, thread)}
    }
  end

  defp project([], _), do: {:ok, []}
  defp project(keys, callback), do: callback.(keys)
end
