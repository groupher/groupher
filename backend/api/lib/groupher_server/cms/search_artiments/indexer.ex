defmodule GroupherServer.CMS.SearchArtiments.Indexer do
  @moduledoc """
  Persistent, idempotent Article indexing entrypoints used by background jobs.

  Business position:

      Resolver / Oban
        -> CMS.SearchArtiments
        -> Indexer
        -> search platform
  """

  require GroupherServer.CMS.ErrorCat

  import Ecto.Query, warn: false
  alias GroupherServer.{CMS, Repo}
  alias Helper.T
  alias CMS.{ErrorCat, SearchArtiments}
  alias CMS.Articles.Pagination
  alias CMS.Communities.Enable
  alias CMS.Gate.Context.Scope.Article, as: ArticleScopeContext
  alias CMS.FrontDesk
  alias CMS.SearchArtiments.{Artiment, Config, Projection}

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticlePublicBody,
    ArticleSnapshot,
    ArticleSnapshotPost,
    Community
  }

  @article_threads Config.article_threads()

  @batch_size 500
  @doc """
  Enqueues a background upsert job for one article.

  The article's thread is resolved through `FrontDesk`, then the indexing
  job is enqueued on the search queue.

  ## Examples

      CMS.SearchArtiments.Indexer.enqueue_upsert(post)

  """
  @spec enqueue_upsert(struct()) :: T.done()
  def enqueue_upsert(article) do
    with {:ok, thread} <- FrontDesk.thread_of(article) do
      enqueue({__MODULE__, :upsert_article, [thread, stable_id(article)]})
    end
  end

  @doc "Enqueues durable synchronization of one Article's current search ranking metrics."
  @spec enqueue_metrics(struct()) :: T.done()
  def enqueue_metrics(article) do
    with {:ok, thread} <- FrontDesk.thread_of(article) do
      enqueue({__MODULE__, :sync_article_metrics, [thread, stable_id(article)]})
    end
  end

  @doc "Enqueues removal of all indexed references associated with one Article."
  @spec enqueue_delete(struct()) :: T.done()
  def enqueue_delete(article) do
    with {:ok, thread} <- FrontDesk.thread_of(article) do
      enqueue_delete(thread, stable_id(article))
    end
  end

  @doc "Enqueues deletion by the canonical Article thread and stable Article id."
  @spec enqueue_delete(Artiment.thread(), Ecto.UUID.t()) :: T.done()
  def enqueue_delete(thread, article_id) do
    enqueue(:delete_article, thread, article_id)
  end

  @doc "在文章物理删除前冻结外部文档键并登记可靠删除。"
  def register_permanent_deletion(%Article{} = article, operation_ref) do
    case GroupherServer.Search.legacy_intent(fn ->
           register_deletion(article, operation_ref)
         end) do
      {:ok, :suppressed} -> {:ok, :suppressed}
      result -> result
    end
  end

  defp register_deletion(article, operation_ref) do
    alias CMS.SearchArtiments.Model.{DocumentKey, DeletionDelivery}
    alias CMS.Interactions.Model.ConsumerProgress
    provider = Atom.to_string(SearchArtiments.platform())
    index = Keyword.get(Config.algolia(), :index_name, "artiments")
    now = DateTime.utc_now(:second)

    progress = %{
      consumer: "search",
      target_type: "article",
      target_ref: article.id,
      type: "upvote",
      emotion: "fixed",
      scope_ref: "stable",
      requested: 1,
      available_at: now,
      oldest_pending_at: now,
      inserted_at: now,
      updated_at: now
    }

    conflict =
      from(p in ConsumerProgress,
        update: [
          inc: [requested: 1],
          set: [oldest_pending_at: coalesce(p.oldest_pending_at, ^now), updated_at: ^now]
        ]
      )

    Repo.insert_all(ConsumerProgress, [progress],
      conflict_target: [:consumer, :target_type, :target_ref, :type, :emotion, :scope_ref],
      on_conflict: conflict
    )

    current =
      Repo.all(
        from(b in ArticleBinding,
          join: c in Community,
          on: c.id == b.community_id,
          where: b.article_id == ^article.id,
          select: c.slug
        )
      )

    existing =
      Repo.all(
        from(k in DocumentKey,
          where:
            k.resource_identity == ^article.id and k.provider == ^provider and
              k.index_name == ^index,
          order_by: k.document_key,
          lock: "FOR UPDATE"
        )
      )
      |> Map.new(&{&1.document_key, &1})

    keys =
      [
        Artiment.article_key(article.thread, article.id)
        | Enum.map(current, &Artiment.article_key(article.thread, article.id, &1))
      ] ++ Map.keys(existing)

    rows =
      Enum.uniq(keys)
      |> Enum.sort()
      |> Enum.map(fn key ->
        row = Map.get(existing, key)

        %{
          provider: provider,
          index_name: index,
          document_key: key,
          resource_identity: article.id,
          latest_document_revision: if(row, do: row.latest_document_revision + 1, else: 1),
          confirmed_revision: if(row, do: row.confirmed_revision, else: 0),
          deleted: true,
          inserted_at: now,
          updated_at: now
        }
      end)

    Repo.insert_all(DocumentKey, rows,
      conflict_target: [:provider, :index_name, :document_key],
      on_conflict: {:replace, [:latest_document_revision, :deleted, :updated_at]}
    )

    deliveries =
      Enum.map(rows, fn row ->
        Map.take(row, [
          :provider,
          :index_name,
          :document_key,
          :resource_identity,
          :inserted_at,
          :updated_at
        ])
        |> Map.merge(%{deletion_id: operation_ref, delete_revision: row.latest_document_revision})
      end)

    Repo.insert_all(DeletionDelivery, deliveries, on_conflict: :nothing)
    {:ok, :registered}
  end

  @doc "Synchronizes one binding's Article search entry after a visibility transition."
  @spec sync_binding(Artiment.thread(), Ecto.UUID.t(), pos_integer()) :: T.done()
  def sync_binding(thread, article_id, community_id) do
    with %Article{thread: ^thread} = article <- Repo.get(Article, article_id),
         %Community{slug: community_slug} <- Repo.get(Community, community_id) do
      case Repo.get_by(ArticleBinding, article_id: article.id, community_id: community_id) do
        nil ->
          # Unmirror removes the binding before its durable visibility task runs.
          delete_binding(thread, article_id, community_slug)

        %ArticleBinding{id: binding_id, inner_id: inner_id} ->
          visible_bindings = Pagination.public_binding_ids(thread)

          if Repo.exists?(
               from(binding in ArticleBinding,
                 where: binding.id == ^binding_id and binding.id in subquery(visible_bindings)
               )
             ) do
            sync_visible_binding(thread, article, community_slug, inner_id)
          else
            delete_binding(thread, article_id, community_slug)
          end
      end
    else
      _ -> {:error, ErrorCat.search_platform("Article visibility binding not found")}
    end
  end

  @doc "Reloads one Article before projection so jobs never depend on stale structs."
  @spec upsert_article(Artiment.thread(), Ecto.UUID.t()) :: T.done()
  def upsert_article(thread, article_id) do
    case public_article(thread, article_id) do
      {:ok, articles} ->
        articles
        |> Enum.reduce_while({:ok, []}, fn article, {:ok, acc} ->
          case Projection.article(thread, article) do
            {:ok, artiment} -> {:cont, {:ok, [artiment | acc]}}
            {:error, ErrorCat.error_pattern(reason: :not_searchable)} -> {:halt, {:delete, acc}}
            {:error, reason} -> {:halt, {:error, reason}}
          end
        end)
        |> case do
          {:ok, artiments} -> SearchArtiments.upsert(Enum.reverse(artiments))
          {:delete, _artiments} -> delete_article(thread, article_id)
          {:error, reason} -> {:error, reason}
        end

      {:error, :not_found} ->
        delete_article(thread, article_id)

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc "Deletes the base Article index key and every community-binding key for that Article."
  @spec delete_article(Artiment.thread(), Ecto.UUID.t()) :: T.done()
  def delete_article(thread, article_id) do
    refs =
      ArticleBinding
      |> join(:inner, [binding], community in Community, on: community.id == binding.community_id)
      |> where([binding, _community], binding.article_id == ^article_id)
      |> select([_binding, community], community.slug)
      |> Repo.all()
      |> Enum.map(&Artiment.article_key(thread, article_id, &1))

    SearchArtiments.delete([Artiment.article_key(thread, article_id) | refs])
  end

  defp sync_visible_binding(thread, article, community_slug, inner_id) do
    case FrontDesk.article(%{
           community: community_slug,
           thread: thread,
           inner_id: inner_id
         }) do
      {:ok, public_article} ->
        with {:ok, artiment} <- Projection.article(thread, public_article),
             {:ok, :pass} <- SearchArtiments.upsert([artiment]) do
          {:ok, :pass}
        end

      {:error, ErrorCat.error_pattern(reason: :not_exist)} ->
        delete_binding(thread, public_article_id(article), community_slug)

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp delete_binding(thread, article_id, community_slug) do
    SearchArtiments.delete([Artiment.article_key(thread, article_id, community_slug)])
  end

  defp public_article_id(%Article{id: article_id}), do: article_id

  @doc "Reloads and partially updates the mutable ranking metrics of one public Article."
  @spec sync_article_metrics(Artiment.thread(), Ecto.UUID.t()) :: T.done()
  def sync_article_metrics(thread, article_id) do
    case metrics_targets(thread, article_id) do
      {:ok, targets} ->
        with {:ok, counts} <- CMS.ArticleStats.search_counts(thread, article_id) do
          metrics =
            Enum.map(targets, fn {community_slug, published_at} ->
              {Artiment.article_key(thread, article_id, community_slug),
               Map.put(counts, :updated_at, published_at)}
            end)

          SearchArtiments.update_metrics(metrics)
        end

      {:error, :not_found} ->
        delete_article(thread, article_id)

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc "构造当前文章互动指标的有效文档键及内容，供可靠发布记录使用。"
  def interaction_metric_projection(article_id) do
    case Repo.get(Article, article_id) do
      nil -> {:ok, []}
      article -> interaction_metric_projection(article.thread, article_id)
    end
  end

  defp interaction_metric_projection(thread, article_id) do
    case metrics_targets(thread, article_id) do
      {:ok, targets} ->
        with {:ok, counts} <- CMS.ArticleStats.search_counts(thread, article_id) do
          {:ok,
           Enum.map(targets, fn {slug, published_at} ->
             {Artiment.article_key(thread, article_id, slug),
              Map.put(counts, :updated_at, published_at)}
           end)}
        end

      {:error, :not_found} ->
        {:ok, []}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc "Rebuilds all public Article projections with bounded database batches."
  @spec reindex_articles() :: T.done()
  def reindex_articles do
    Enum.reduce_while(@article_threads, {:ok, :pass}, fn thread, {:ok, :pass} ->
      case reindex_thread(thread, nil) do
        {:ok, :pass} -> {:cont, {:ok, :pass}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp enqueue(action, thread, ref) do
    case GroupherServer.Search.legacy_intent(fn ->
           SearchArtiments.queue().enqueue({action, thread, ref})
         end) do
      {:ok, :suppressed} -> {:ok, :pass}
      result -> result
    end
  end

  defp enqueue({__MODULE__, :upsert_article, [thread, article_id]}) do
    enqueue(:upsert_article, thread, article_id)
  end

  defp enqueue({__MODULE__, :sync_article_metrics, [thread, article_id]}) do
    enqueue(:sync_article_metrics, thread, article_id)
  end

  defp reindex_thread(thread, after_id) do
    case thread in @article_threads do
      true ->
        articles =
          Article
          |> where([article], article.thread == ^thread)
          |> after_article(after_id)
          |> order_by([article], asc: article.id)
          |> limit(^@batch_size)
          |> Repo.all()

        case articles do
          [] ->
            {:ok, :pass}

          roots ->
            with {:ok, public_articles} <- load_public_articles(thread, roots),
                 {:ok, artiments} <- project_batch(thread, public_articles),
                 {:ok, :pass} <- SearchArtiments.upsert(artiments, wait_for_task: true) do
              reindex_thread(thread, List.last(roots).id)
            end
        end

      false ->
        {:error, ErrorCat.invalid_search_artiment("unsupported Article thread")}
    end
  end

  defp project_batch(thread, articles) do
    Enum.reduce_while(articles, {:ok, []}, fn article, {:ok, acc} ->
      case Projection.article(thread, article) do
        {:ok, artiment} -> {:cont, {:ok, [artiment | acc]}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, artiments} -> {:ok, Enum.reverse(artiments)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp after_article(query, nil), do: query
  defp after_article(query, article_id), do: where(query, [article], article.id > ^article_id)

  defp load_public_articles(thread, roots) do
    roots
    |> Enum.reduce_while({:ok, []}, fn root, {:ok, batches} ->
      case public_article_for(thread, root) do
        {:ok, articles} -> {:cont, {:ok, [Enum.reverse(articles) | batches]}}
        {:error, :not_found} -> {:cont, {:ok, batches}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, batches} -> {:ok, batches |> Enum.reverse() |> List.flatten()}
      {:error, reason} -> {:error, reason}
    end
  end

  defp metrics_targets(:post, article_id) do
    scope = CMS.Gate.scope(Article, nil, :read, ArticleScopeContext.public(:post))

    targets =
      Repo.all(
        from([post, gate_community: community, gate_article_public: public] in scope,
          left_join: dashboard in assoc(community, :dashboard),
          left_join: body in ArticlePublicBody,
          on: body.article_id == public.article_id and body.snapshot_id == public.snapshot_id,
          left_join: snapshot in ArticleSnapshot,
          on: snapshot.id == public.snapshot_id and snapshot.article_id == post.id,
          left_join: extension in ArticleSnapshotPost,
          on: extension.snapshot_id == snapshot.id,
          where: post.id == ^article_id,
          select:
            {community.slug, public.published_at, dashboard.enable,
             not is_nil(body.snapshot_id) and not is_nil(snapshot.id),
             not is_nil(extension.snapshot_id)}
        )
      )

    # The full public view uses published_at as updated_at. Keep that timestamp
    # and check projection presence without loading the stored content.
    Enum.reduce_while(targets, {:ok, []}, fn
      {slug, published_at, enable, public_ready?, post_ready?}, {:ok, acc} ->
        case Enable.thread?(%{dashboard: %{enable: enable}}, :post) do
          {:ok, :post} when not public_ready? ->
            {:cont, {:ok, acc}}

          {:ok, :post} when not post_ready? ->
            {:halt, {:error, :article_snapshot_projection_missing}}

          {:ok, :post} ->
            {:cont, {:ok, [{slug, published_at} | acc]}}

          {:error, _reason} = error ->
            {:halt, error}
        end
    end)
    |> case do
      {:ok, []} -> {:error, :not_found}
      {:ok, entries} -> {:ok, Enum.reverse(entries)}
      {:error, _reason} = error -> error
    end
  end

  defp metrics_targets(thread, article_id) do
    with {:ok, articles} <- public_article(thread, article_id) do
      {:ok, Enum.map(articles, &{&1.community.slug, &1.updated_at})}
    end
  end

  defp public_article(thread, article_id) do
    case Repo.get(Article, article_id) do
      %Article{thread: ^thread} = article -> public_article_for(thread, article)
      _ -> {:error, :not_found}
    end
  end

  defp public_article_for(thread, %Article{id: article_id, thread: article_thread})
       when article_thread == thread do
    visible_bindings = Pagination.public_binding_ids(thread)

    bindings =
      ArticleBinding
      |> join(:inner, [binding], community in Community, on: community.id == binding.community_id)
      |> where(
        [binding, _community],
        binding.article_id == ^article_id and binding.id in subquery(visible_bindings)
      )
      |> select([binding, community], {binding.inner_id, community.slug})
      |> Repo.all()

    result =
      Enum.reduce_while(bindings, {:ok, []}, fn {inner_id, community}, {:ok, acc} ->
        case FrontDesk.article(%{community: community, thread: thread, inner_id: inner_id}) do
          {:ok, public} -> {:cont, {:ok, [public | acc]}}
          {:error, ErrorCat.error_pattern(reason: :not_exist)} -> {:cont, {:ok, acc}}
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)

    case result do
      {:ok, []} -> {:error, :not_found}
      {:ok, articles} -> {:ok, Enum.reverse(articles)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp stable_id(%Article{id: article_id}), do: article_id
  defp stable_id(%{article_id: article_id}) when is_binary(article_id), do: article_id
  defp stable_id(%{id: article_id}) when is_binary(article_id), do: article_id
end
