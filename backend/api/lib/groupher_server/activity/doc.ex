defmodule GroupherServer.Activity.Doc do
  @moduledoc """
  Owns stable Article Doc Activity actions and projections.

      Doc command -> Doc Activity contract -> DocLog
  """

  use GroupherServer.Activity.ArtimentEvent,
    thread: :doc,
    schema: GroupherServer.Activity.Model.DocLog,
    stream_field: :article_id

  alias GroupherServer.{Activity, Repo}
  alias Activity.{ErrorCat, Event}
  alias Activity.Model.DocLog

  @doc """
  校验每条发布事件后批量写入 DocLog。记录序号和时间由数据库生成。
  非空批次要求调用方持有发布事务，写入失败时由调用方整体回滚。

  ## Examples

  在发布事务中，用待发布快照和社区绑定构造一条事件。操作序号沿用发布计划中的位置。

      entry = %{
        article_id: resource.row.article.id,
        community_id: community.id,
        inner_id: resource.binding.inner_id,
        title: resource.snapshot.title,
        snapshot_id: resource.snapshot.id,
        operation_index: 4
      }
      GroupherServer.Activity.Doc.log_publications_batch([entry], actor, operation_ref)

  成功返回 `{:ok, :pass}`。空列表也返回该结果，不写入记录。
  """
  def log_publications_batch([], _, _), do: {:ok, :pass}

  def log_publications_batch(entries, actor, operation_ref) when is_list(entries) do
    with true <- Repo.in_transaction?(),
         {:ok, rows} <- publication_rows(entries, actor, operation_ref) do
      case Repo.insert_all(DocLog, rows, on_conflict: :nothing, conflict_target: [:event_ref]) do
        {count, _} when count == length(rows) -> {:ok, :pass}
        _ -> {:error, ErrorCat.duplicate_event()}
      end
    else
      false -> {:error, ErrorCat.append_failed()}
      {:error, _} = error -> error
    end
  end

  defp publication_rows(entries, actor, operation_ref) do
    Enum.reduce_while(entries, {:ok, []}, fn entry, {:ok, rows} ->
      case publication_row(entry, actor, operation_ref) do
        {:ok, row} -> {:cont, {:ok, [row | rows]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, rows} -> {:ok, Enum.reverse(rows)}
      error -> error
    end
  end

  defp publication_row(
         %{
           article_id: _,
           community_id: _,
           title: _,
           inner_id: _,
           snapshot_id: snapshot_id,
           operation_index: index
         } = entry,
         actor,
         operation_ref
       ) do
    resource = Map.put(entry, :thread, :doc)

    opts = [
      actor: actor,
      operation_ref: operation_ref,
      operation_index: index,
      metadata: %{snapshot_id: snapshot_id}
    ]

    with {:ok, attrs} <- Event.validated_attrs(__MODULE__, resource, :published, opts),
         {:ok, log} <- DocLog.changeset(%DocLog{}, attrs) |> Ecto.Changeset.apply_action(:insert) do
      fields = DocLog.__schema__(:fields) -- [:id, :record_sequence, :recorded_at]
      {:ok, Map.take(log, fields)}
    else
      {:error, %Ecto.Changeset{} = invalid} ->
        {:error, ErrorCat.append_failed(%{fields: Keyword.keys(invalid.errors)})}

      {:error, _} = error ->
        error
    end
  end

  defp publication_row(_, _, _), do: {:error, ErrorCat.invalid_payload()}

  @contracts %{
    created: Event.contract([], [], [:article_log, :community_log]),
    title_changed: Event.contract([:title], [:snapshot_id], [:article_log, :community_log]),
    body_updated:
      Event.contract(
        [:schema_version, :summary],
        [:snapshot_id],
        [:article_log, :community_log]
      ),
    published: Event.contract([], [:snapshot_id], [:article_log, :community_log]),
    trashed: Event.contract([], [], [:community_log]),
    restored: Event.contract([], [], [:article_log, :community_log]),
    archived: Event.contract([], [:batch], [:article_log, :community_log]),
    permanently_deleted: Event.contract([], [], [:community_log]),
    comment_created: Event.contract([], [], []) |> Event.contract_only(),
    comment_updated: Event.contract([], [], []) |> Event.contract_only()
  }

  @doc """
  Returns Doc's classified Activity contracts.

  ## Examples

      Activity.Doc.contracts()[:published].classification
  """
  def contracts, do: Event.classify_contracts(@contracts)
end
