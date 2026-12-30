defmodule GroupherServer.CMS.DocTree.Publish.ReleaseResources do
  @moduledoc """
  在发布事务内把已加锁的队列成员、来源内容与审批选版一一配对。

      Dequeue.load_locked + 已核准的快照 ID → 选版与默认副本对齐

  不跨事务缓存。消费阶段仍须读取写入后的默认副本并核对封存结果。

      QueueRelease -> ReleaseResources -> SelectPublic / AlignDefault
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.DocTree.Publish.ContentState
  alias CMS.Model.ArticleSnapshot

  @enforce_keys [:row, :snapshot, :candidate, :document]
  defstruct @enforce_keys ++ [:previous, :binding, :instance]

  @doc "锁定已核准快照，校验完整成员及来源修订，再批量读取不可变内容。"
  def lock(%{rows: []}, snapshots) when map_size(snapshots) == 0, do: {:ok, []}

  def lock(%{rows: rows, documents: documents}, snapshots) do
    ids = Map.values(snapshots)

    versions =
      Repo.all(from(s in ArticleSnapshot, where: s.id in ^ids, order_by: s.id, lock: "FOR SHARE"))
      |> Repo.preload(:body)
      |> Map.new(&{&1.id, &1})

    selected = Enum.map(rows, &versions[snapshots[&1.article.id]])
    inputs = Enum.zip([rows, documents, selected])

    with true <- length(rows) == length(documents) and length(rows) == map_size(snapshots),
         true <- Enum.all?(inputs, &matches?/1),
         {:ok, states} <- ContentState.load_batch(selected) do
      resources =
        Enum.zip_with(inputs, states, fn {row, document, snapshot}, candidate ->
          %__MODULE__{row: row, document: document, snapshot: snapshot, candidate: candidate}
        end)

      {:ok, resources}
    else
      false -> {:error, :doc_public_source_mismatch}
      {:error, _} = error -> error
    end
  end

  defp matches?({row, document, %ArticleSnapshot{} = version}) do
    document.article_id == row.article.id and document.default_revision == row.default.revision and
      version.article_id == row.article.id and version.source_working_copy_id == row.copy.id and
      version.source_revision == row.copy.revision
  end

  defp matches?(_), do: false
end
