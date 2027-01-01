defmodule GroupherServer.CMS.DocTree.DefaultCopy do
  @moduledoc """
  Owns the optional default-copy reference of a branch-free Doc.

      admitted Docs transaction -> Article / Lifecycle locks -> create or remove D and its body

  Callers own site locking, admission, content comparison and rollback. Reads never create D.
  """
  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Articles.WorkingCopy.{Deleter, Snapshotter}

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticleLifecycle,
    ArticlePublic,
    ArticleSnapshot,
    ArticleWorkingCopy,
    DocsQueueArticle,
    DocsPostPublishConflict
  }

  @doc "Loads and checks the current default owner and Public under the Article lock."
  def load(community, article_id), do: load_state(community, article_id, :locked)

  @doc "在调用方的一致读事务中核对默认副本和公开头，供只读投影使用。"
  def load_snapshot(community, article_id), do: load_state(community, article_id, :snapshot)

  defp load_state(community, article_id, mode) do
    with true <- Repo.in_transaction?(),
         %Article{thread: :doc} = article <-
           fetch_one(from(a in Article, where: a.id == ^article_id), mode),
         true <-
           Repo.exists?(
             from(b in ArticleBinding,
               where: b.article_id == ^article_id and b.community_id == ^community.id
             )
           ),
         %ArticleLifecycle{state: state} = lifecycle when state not in [:deleted, :destroy] <-
           fetch_one(from(l in ArticleLifecycle, where: l.article_id == ^article_id), mode) do
      work =
        fetch_one(
          from(w in ArticleWorkingCopy,
            where:
              w.article_id == ^article_id and w.scope_type == :default and
                w.scope_id == ^article_id
          ),
          mode
        )

      public = fetch_one(from(p in ArticlePublic, where: p.article_id == ^article_id), mode)

      valid =
        case work do
          nil ->
            state in [:published, :archived] and not is_nil(public) and
              not blocked?(article_id)

          %ArticleWorkingCopy{} ->
            true
        end

      if valid do
        {:ok, %{article: article, lifecycle: lifecycle, work: work, public: public}}
      else
        {:error, :invalid_doc_lifecycle}
      end
    else
      _ -> {:error, :invalid_doc_lifecycle}
    end
  end

  defp fetch_one(query, :locked), do: Repo.one(lock(query, "FOR UPDATE"))
  defp fetch_one(query, :snapshot), do: Repo.one(query)

  @doc "Creates D from the current public Snapshot only when absent; also used before deleting Public."
  def ensure(community, article_id, snapshot_id, actor) do
    with {:ok, state} <- load(community, article_id),
         %ArticlePublic{snapshot_id: ^snapshot_id} <- state.public do
      case state.work do
        %ArticleWorkingCopy{} = work ->
          {:ok, work}

        nil ->
          with {:ok, work} <-
                 Snapshotter.fork_snapshot_in_transaction(
                   snapshot_id,
                   %{scope_type: :default, scope_id: article_id, article_id: article_id},
                   actor
                 ) do
            {:ok, work}
          end
      end
    else
      {:error, _} = error -> error
      _ -> {:error, :public_conflict}
    end
  end

  @doc "Deletes a checked clean D after Q and conflict references have been removed."
  def remove(community, %ArticleWorkingCopy{} = work) do
    case remove_if_unused(community, work) do
      {:ok, :retained} -> {:error, :invalid_doc_lifecycle}
      result -> result
    end
  end

  @doc "发布后保留其他队列或冲突仍引用的默认副本。副本身份和版本失配仍须回滚。"
  def remove_if_unused(community, %ArticleWorkingCopy{} = work) do
    with {:ok, state} <- load(community, work.article_id),
         true <-
           not is_nil(state.work) and state.work.id == work.id and
             state.work.revision == work.revision,
         true <- not is_nil(state.lifecycle.first_published_at),
         %ArticlePublic{} <- state.public do
      if blocked?(work.article_id) do
        {:ok, :retained}
      else
        Deleter.delete_in_transaction(state.article, state.work)
      end
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_doc_lifecycle}
    end
  end

  @doc "清理已核对的 D，先复核所有版本及公开状态，再排除仍有引用的文章。"
  def batch_remove_if_unused(_, []), do: {:ok, %{deleted: [], retained: []}}

  def batch_remove_if_unused(community, works) do
    ids = Enum.sort(Enum.map(works, & &1.article_id))

    with true <- Repo.in_transaction?() and length(ids) == length(Enum.uniq(ids)),
         articles <-
           Repo.all(
             from(a in Article,
               where: a.id in ^ids and a.thread == :doc,
               order_by: a.id,
               lock: "FOR UPDATE"
             )
           )
           |> Map.new(&{&1.id, &1}),
         bindings <-
           Repo.all(
             from(b in ArticleBinding,
               where: b.article_id in ^ids and b.community_id == ^community.id,
               select: b.article_id
             )
           ),
         lifecycles <-
           Repo.all(
             from(l in ArticleLifecycle,
               where:
                 l.article_id in ^ids and l.state not in [:deleted, :destroy] and
                   not is_nil(l.first_published_at),
               order_by: l.article_id,
               lock: "FOR UPDATE",
               select: l.article_id
             )
           ),
         defaults <-
           Repo.all(
             from(w in ArticleWorkingCopy,
               where:
                 w.article_id in ^ids and w.scope_type == :default and w.scope_id == w.article_id,
               order_by: w.id,
               lock: "FOR UPDATE"
             )
           )
           |> Map.new(&{&1.article_id, &1}),
         heads <-
           Repo.all(
             from(p in ArticlePublic,
               where: p.article_id in ^ids,
               order_by: p.article_id,
               lock: "FOR UPDATE",
               select: p.article_id
             )
           ),
         true <-
           map_size(articles) == length(ids) and length(bindings) == length(ids) and
             length(lifecycles) == length(ids) and length(heads) == length(ids),
         true <-
           Enum.all?(works, fn work ->
             match?(
               %ArticleWorkingCopy{id: id, revision: revision}
               when id == work.id and revision == work.revision,
               defaults[work.article_id]
             )
           end) do
      queued =
        Repo.all(from(m in DocsQueueArticle, where: m.article_id in ^ids, select: m.article_id))

      conflicts =
        Repo.all(
          from(c in DocsPostPublishConflict, where: c.article_id in ^ids, select: c.article_id)
        )

      blocked = MapSet.new(queued ++ conflicts)
      {retained, deleted} = Enum.split_with(ids, &MapSet.member?(blocked, &1))
      pairs = Enum.map(deleted, &{articles[&1], defaults[&1]})

      with {:ok, :deleted} <- Deleter.delete_docs_batch_in_transaction(pairs) do
        {:ok, %{deleted: deleted, retained: retained}}
      end
    else
      _ -> {:error, :invalid_doc_lifecycle}
    end
  end

  @doc "Returns an authorized editor source without initializing a working copy."
  def read(community, article_id, actor) do
    Repo.transact(fn ->
      with {:ok, :acquired} <- CMS.DocTree.Publish.SiteLock.acquire(community),
           {:ok, article} <-
             CMS.Gate.check_working_copy_read_in_transaction(
               actor,
               %Article{id: article_id, thread: :doc},
               community
             ),
           {:ok, state} <- load(community, article.id),
           true <- state.lifecycle.state in [:draft, :published] do
        snapshot = if state.public, do: Repo.get(ArticleSnapshot, state.public.snapshot_id)
        {:ok, %{working_copy: state.work, public_snapshot: snapshot}}
      else
        false -> {:error, :invalid_doc_lifecycle}
        {:error, _} = error -> error
      end
    end)
  end

  defp blocked?(id) do
    Repo.exists?(from(m in DocsQueueArticle, where: m.article_id == ^id)) or
      Repo.exists?(from(c in DocsPostPublishConflict, where: c.article_id == ^id))
  end
end
