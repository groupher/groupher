defmodule GroupherServer.CMS.DocTree.Publish.Queue.Dequeue do
  @moduledoc """
  Removes Queue members and their copies after locked discard confirmation.

      admitted Docs command -> site / Queue / content locks -> confirmation -> remove Q

  The caller owns Gate, Lifecycle and tree dependency handling, supplies the
  complete operation, and must roll back the transaction on every error. The
  Queue revision is advanced once here; an encompassing tree operation must
  not advance it again for changes belonging to the same command.
  """

  import Ecto.Query

  alias GroupherServer.{CMS, Repo}
  alias CMS.Articles.WorkingCopy.Deleter
  alias CMS.DocTree.Publish.{ContentState, Queue}

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticleSnapshot,
    ArticleWorkingCopy,
    Community,
    DocsPublishQueue,
    DocsQueueArticle
  }

  @doc "Removes the complete affected batch after validating the bound confirmation."
  def batch_remove(community, queue, revision, ids, operation, confirmation, operation_ref)

  def batch_remove(
        %Community{} = community,
        %DocsPublishQueue{} = queue,
        revision,
        ids,
        operation,
        confirmation,
        operation_ref
      )
      when is_integer(revision) and revision >= 0 and is_list(ids) and is_map(operation) do
    with {:ok, ids} <- normalize_ids(ids),
         {:ok, queue} <- Queue.advance(community, queue, %{queue_revision: revision}, []),
         {:ok, locked} <- load_locked(community, queue, ids),
         {:ok, _} <- Queue.check_discard(operation, revision, locked.documents, confirmation),
         {:ok, :pass} <- remove_members(locked),
         {:ok, queue} <-
           Queue.advance(
             community,
             queue,
             %{queue_revision: revision},
             [:queue_revision],
             operation_ref
           ) do
      {:ok, %{queue: queue, article_ids: ids}}
    end
  end

  def batch_remove(_, _, _, _, _, _, _), do: {:error, :invalid_queue_members}

  @doc "Casts Queue member IDs to UUIDs, rejects duplicates, and returns them in stable order."
  def normalize_ids([]), do: {:error, :invalid_queue_members}

  def normalize_ids(ids) do
    Enum.reduce_while(ids, {:ok, MapSet.new()}, fn id, {:ok, result} ->
      case Ecto.UUID.cast(id) do
        {:ok, id} ->
          if MapSet.member?(result, id) do
            {:halt, {:error, :invalid_queue_members}}
          else
            {:cont, {:ok, MapSet.put(result, id)}}
          end

        :error ->
          {:halt, {:error, :invalid_queue_members}}
      end
    end)
    |> case do
      {:ok, result} -> {:ok, result |> MapSet.to_list() |> Enum.sort()}
      error -> error
    end
  end

  @doc "Locks the requested Articles, bindings, Queue members, copies, and source Snapshots for removal."
  def load_locked(community, queue, ids), do: load_locked(community, queue, ids, nil)

  @doc "发布时复用 Affected 已按文章 ID 加锁的行，保留绑定和候选的独立锁。"
  def load_locked(
        %{id: id, docs_collection_id: collection_id} = community,
        %{community_id: id, collection_id: collection_id} = queue,
        ids,
        affected
      )
      when is_binary(collection_id) do
    articles = locked_articles(ids, affected)

    bindings =
      Repo.all(
        from(b in ArticleBinding,
          where: b.article_id in ^ids and b.community_id == ^community.id,
          order_by: b.article_id,
          lock: "FOR SHARE"
        )
      )

    members =
      Repo.all(
        from(m in DocsQueueArticle,
          where: m.queue_id == ^queue.id and m.article_id in ^ids,
          order_by: m.article_id,
          lock: "FOR UPDATE"
        )
      )

    copy_ids = Enum.map(members, & &1.working_copy_id)
    snapshot_ids = Enum.map(members, & &1.source_snapshot_id)

    works =
      Repo.all(
        from(w in ArticleWorkingCopy,
          where: w.article_id in ^ids and (w.scope_type == :default or w.id in ^copy_ids),
          order_by: w.id,
          lock: "FOR UPDATE"
        )
      )

    snapshots =
      Repo.all(
        from(s in ArticleSnapshot,
          where: s.id in ^snapshot_ids,
          order_by: s.id,
          lock: "FOR SHARE"
        )
      )

    cond do
      length(articles) != length(ids) or
          Enum.any?(articles, &(not match?(%Article{thread: :doc}, &1))) ->
        {:error, :invalid_doc_identity}

      length(bindings) != length(ids) or Enum.any?(bindings, &(&1.thread != :doc)) ->
        {:error, :invalid_doc_binding}

      not matching_bindings?(bindings, affected) ->
        {:error, :invalid_doc_binding}

      length(members) != length(ids) ->
        {:error, :queue_member_not_found}

      true ->
        build_documents(queue, articles, bindings, members, works, snapshots)
    end
  end

  def load_locked(_, _, _, _), do: {:error, :queue_not_found}

  defp locked_articles(ids, nil) do
    Repo.all(from(a in Article, where: a.id in ^ids, order_by: a.id, lock: "FOR KEY SHARE"))
  end

  defp locked_articles(ids, %{articles: articles}) do
    Enum.map(ids, fn id ->
      case articles[id] do
        %Article{id: ^id} = article -> article
        _ -> nil
      end
    end)
  end

  defp matching_bindings?(_, nil), do: true

  defp matching_bindings?(bindings, %{bindings: expected}) do
    Enum.all?(bindings, &(&1 == expected[&1.article_id]))
  end

  defp build_documents(queue, articles, bindings, members, works, snapshots) do
    bindings = Map.new(bindings, &{&1.article_id, &1})
    defaults = Map.new(Enum.filter(works, &(&1.scope_type == :default)), &{&1.article_id, &1})
    copies = Map.new(works, &{&1.id, &1})
    snapshots = Map.new(snapshots, &{&1.id, &1})
    articles = Map.new(articles, &{&1.id, &1})

    Enum.reduce_while(members, {:ok, []}, fn member, {:ok, rows} ->
      with %ArticleWorkingCopy{} = default <- defaults[member.article_id],
           true <- default.scope_id == member.article_id,
           %ArticleWorkingCopy{} = copy <- copies[member.working_copy_id],
           true <-
             copy.article_id == member.article_id and copy.scope_type == :workspace and
               copy.scope_id == queue.id,
           %ArticleSnapshot{} = source <- snapshots[member.source_snapshot_id],
           true <-
             source.article_id == member.article_id and
               source.source_working_copy_id == default.id do
        row = %{
          article: Map.fetch!(articles, member.article_id),
          binding: Map.fetch!(bindings, member.article_id),
          member: member,
          copy: copy,
          default: default,
          source: source
        }

        {:cont, {:ok, [row | rows]}}
      else
        _ -> {:halt, {:error, :invalid_queue_member_owner}}
      end
    end)
    |> case do
      {:ok, rows} -> load_documents(Enum.reverse(rows))
      error -> error
    end
  end

  defp load_documents(rows) do
    owners = Enum.flat_map(rows, &[&1.default, &1.copy, &1.source])

    with {:ok, states} <- ContentState.load_batch(owners) do
      documents =
        Enum.zip_with(rows, Enum.chunk_every(states, 3), fn row, [default, copy, source] ->
          %{
            article_id: row.article.id,
            default_revision: row.default.revision,
            source: source,
            queue: copy,
            default: default
          }
        end)

      {:ok, %{documents: documents, rows: rows}}
    end
  end

  @doc "Deletes the locked Queue members and their working copies within the caller's transaction."
  def remove_members(%{rows: []}), do: {:ok, :pass}

  def remove_members(%{rows: [first | _] = rows}) do
    queue_id = first.member.queue_id
    ids = Enum.map(rows, & &1.article.id)
    copies = Enum.map(rows, & &1.copy.id)

    with true <- Repo.in_transaction?(),
         true <-
           Enum.all?(rows, fn row ->
             row.member.queue_id == queue_id and row.member.article_id == row.article.id and
               row.member.working_copy_id == row.copy.id and row.copy.scope_id == queue_id
           end),
         {count, _} when count == length(rows) <-
           Repo.delete_all(
             from(m in DocsQueueArticle,
               where:
                 m.queue_id == ^queue_id and m.article_id in ^ids and m.working_copy_id in ^copies
             )
           ),
         {:ok, :deleted} <-
           Deleter.delete_docs_batch_in_transaction(Enum.map(rows, &{&1.article, &1.copy})) do
      {:ok, :pass}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_queue_members}
    end
  end
end
