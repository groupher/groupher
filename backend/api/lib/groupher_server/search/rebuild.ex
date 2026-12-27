defmodule GroupherServer.Search.Rebuild do
  @moduledoc """
  停机重建 Artiments 索引。调用方必须先停止 CMS 写入和后台任务。

      独占索引状态 -> 清除活动内容 -> 分批重投及核验 -> 原子切换 rebuild_id
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo, Search}
  alias Search.Documents
  alias Search.Model.{Document, IndexState}

  @doc "从头重投，任何批次失败都回滚内容及索引标识。"
  def run(batch_size \\ 100) when batch_size in 1..100 do
    Repo.transact(
      fn ->
        with {:ok, _} <- Search.IndexOwnership.admit_projection(),
             {:ok, state} <- begin_rebuild(),
             active = from(d in Document, where: d.state == :active),
             {_, _} <- Repo.delete_all(active),
             {:ok, count} <- scopes(0, batch_size, 0),
             true <- Repo.aggregate(active, :count) == count,
             {:ok, state} <- finish(state) do
          {:ok, %{rebuild_id: state.rebuild_id, active_count: count}}
        else
          false -> {:error, :rebuild_verification_failed}
          error -> error
        end
      end,
      timeout: :infinity
    )
  end

  defp begin_rebuild do
    case Repo.one(
           from(s in IndexState,
             where: s.index_name == "artiments",
             lock: "FOR UPDATE SKIP LOCKED"
           )
         ) do
      %IndexState{} = state ->
        state |> Ecto.Changeset.change(state: :rebuilding) |> Repo.update()

      nil ->
        {:error, :index_unavailable}
    end
  end

  defp finish(state) do
    state
    |> Ecto.Changeset.change(state: :ready, rebuild_id: Ecto.UUID.generate())
    |> Repo.update()
  end

  defp scopes(after_id, size, count) do
    case CMS.search_rebuild_scopes(after_id, size) do
      {:ok, []} ->
        {:ok, count}

      {:ok, page} ->
        with {:ok, count} <- restore_scopes(page, size, count) do
          {scope, _} = List.last(page)
          scopes(scope.id, size, count)
        end

      error ->
        error
    end
  end

  defp restore_scopes(page, size, count) do
    Enum.reduce_while(page, {:ok, count}, fn scope, {:ok, total} ->
      case restore_scope(scope, nil, size, total) do
        {:ok, _} = result -> {:cont, result}
        error -> {:halt, error}
      end
    end)
  end

  defp restore_scope(scope, after_key, size, count) do
    case CMS.search_rebuild_batch(scope, after_key, size) do
      {:ok, {[], []}} ->
        {:ok, count}

      {:ok, {keys, rows}} ->
        with {:ok, added} <- Documents.restore_in_transaction(rows) do
          restore_scope(scope, List.last(keys), size, count + added)
        end

      error ->
        error
    end
  end
end
