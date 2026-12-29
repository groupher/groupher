defmodule GroupherServer.CMS.Interactions.Consumers.Publications do
  @moduledoc """
  消费已发布统计的合并搜索与缓存意图，区分实际覆盖代次及远端确认。

      published revision -> durable document keys / cache scope -> external effect -> confirmation
  """

  import Ecto.Query
  alias GroupherServer.{CMS, PublicCache, Repo}
  alias CMS.Interactions.Model.ConsumerProgress
  alias CMS.Outbox.{InteractionProgress, InteractionWork}
  alias CMS.SearchArtiments
  alias SearchArtiments.{Config, Indexer, Model.DocumentKey, Model.DeletionDelivery}

  @doc "定期重放有确认记录的远端文档期望，修复迟到的无条件外部写入。"
  def enqueue_due_reconciliations do
    case GroupherServer.Search.legacy_intent(&enqueue_due/0) do
      {:ok, :suppressed} -> {:ok, 0}
      result -> result
    end
  end

  defp enqueue_due do
    now = DateTime.utc_now(:second)
    cutoff = DateTime.add(now, -300, :second)

    ids =
      Repo.all(
        from(k in DocumentKey,
          join: p in ConsumerProgress,
          on:
            p.consumer == "search" and p.target_type == "article" and
              p.target_ref == type(k.resource_identity, :string) and p.type == "upvote" and
              p.emotion == "fixed" and p.scope_ref == "stable",
          where: k.updated_at <= ^cutoff and p.status == :pending and p.requested == p.applied,
          order_by: [asc: k.updated_at, asc: k.id],
          limit: 25,
          select: p.id
        )
      )
      |> Enum.uniq()

    {count, _} =
      Repo.update_all(
        from(p in ConsumerProgress,
          where: p.id in ^ids and p.status == :pending and p.requested == p.applied
        ),
        inc: [requested: 1],
        set: [oldest_pending_at: now, updated_at: now]
      )

    {:ok, count}
  end

  @doc "运行一批已发布统计衍生的搜索、缓存或 Ticket 修复工作。"
  def run(role) when role in [:search, :cache, :ticket_repair] do
    with {:ok, claims} <- take(role) do
      {:ok, deliver(role, claims)}
    end
  end

  defp take(:search) do
    with {:ok, _} <- InteractionProgress.recover("search") do
      InteractionProgress.claim("search")
    end
  end

  defp take(role), do: InteractionWork.take(:progress, Atom.to_string(role), 25, 25)

  if Application.compile_env(:groupher_server, :env) == :test do
    @doc "仅交付测试夹具对应的缓存刷新。"
    def run_cache_target(type, ref) do
      with {:ok, claims} <- InteractionProgress.claim_preview_target("cache", type, ref) do
        {:ok, deliver(:cache, claims)}
      end
    end

    @doc "仅处理指定文章本次搜索交付，不领取或恢复其他目标。"
    def run_search_target(target_ref) when is_binary(target_ref) do
      with {:ok, claims} <- InteractionProgress.claim_search_target(target_ref) do
        {:ok, deliver(:search, claims)}
      end
    end
  end

  defp deliver(:cache, claims) do
    claims
    |> Enum.group_by(&{&1.target_type, &1.target_ref})
    |> Enum.flat_map(fn {_target, group} -> cache_group(group) end)
  end

  defp deliver(role, claims), do: Enum.map(claims, &consume(role, &1))

  defp consume(role, claim) do
    result =
      safely(fn ->
        case role do
          :search -> search(claim)
          :ticket_repair -> ticket_repair(claim)
        end
      end)

    finish(claim, result)
  end

  defp safely(fun) do
    fun.()
  rescue
    _error in [Postgrex.Error, DBConnection.ConnectionError] ->
      {:error, :publication_delivery_sql_failure}
  end

  defp finish(claim, result) do
    case result do
      {:ok, outcome} ->
        outcome

      {:error, :stale_interaction_progress} ->
        if claim.consumer == "search", do: reconcile(claim), else: :superseded

      {:error, reason} ->
        InteractionProgress.fail(claim, failure_code(reason))
    end
  end

  defp search(claim) do
    if SearchArtiments.platform() == SearchArtiments.Disabled do
      confirm(claim, claim.requested)
    else
      with {:ok, prepared} <- Repo.transact_result(fn -> prepare_search(claim) end),
           {:ok, _} <- SearchArtiments.delete_confirmed(prepared.deleted),
           {:ok, _} <- SearchArtiments.update_metrics_confirmed(prepared.metrics) do
        Repo.transact_result(fn ->
          with {:ok, _} <- InteractionProgress.lock(claim),
               {:ok, _} <- confirm_keys(prepared.keys),
               {:ok, :confirmed} <- InteractionProgress.confirm(claim, prepared.generation) do
            {:ok, :delivered}
          end
        end)
      end
    end
  end

  defp prepare_search(claim) do
    with {:ok, progress} <- InteractionProgress.lock(claim),
         {:ok, metrics} <- Indexer.interaction_metric_projection(progress.target_ref) do
      provider = Atom.to_string(SearchArtiments.platform())
      index = Keyword.get(Config.algolia(), :index_name, "artiments")
      current = Map.new(metrics)

      existing =
        Repo.all(
          from(k in DocumentKey,
            where:
              k.provider == ^provider and k.index_name == ^index and
                k.resource_identity == ^progress.target_ref,
            order_by: k.document_key,
            lock: "FOR UPDATE"
          )
        )
        |> Map.new(&{&1.document_key, &1})

      keys = Enum.uniq(Map.keys(current) ++ Map.keys(existing)) |> Enum.sort()
      now = DateTime.utc_now(:second)

      planned =
        Enum.map(keys, fn key ->
          row = Map.get(existing, key)
          deleted = not Map.has_key?(current, key)

          %{
            provider: provider,
            index_name: index,
            document_key: key,
            resource_identity: progress.target_ref,
            latest_document_revision: if(row, do: row.latest_document_revision + 1, else: 1),
            confirmed_revision: if(row, do: row.confirmed_revision, else: 0),
            deleted: deleted,
            inserted_at: now,
            updated_at: now
          }
        end)

      Repo.insert_all(DocumentKey, planned,
        conflict_target: [:provider, :index_name, :document_key],
        on_conflict: {:replace, [:latest_document_revision, :deleted, :updated_at]}
      )

      {:ok,
       %{
         keys: planned,
         deleted: for(key <- planned, key.deleted, do: key.document_key),
         metrics: metrics,
         generation: progress.requested
       }}
    end
  end

  defp confirm_keys([]), do: {:ok, 0}

  defp confirm_keys(keys) do
    versions =
      Enum.map(
        keys,
        &Map.take(&1, [:provider, :index_name, :document_key, :latest_document_revision])
      )

    {count, _} =
      Repo.update_all(
        from(k in DocumentKey,
          join:
            v in values(versions, %{
              provider: :string,
              index_name: :string,
              document_key: :string,
              latest_document_revision: :integer
            }),
          on:
            k.provider == v.provider and k.index_name == v.index_name and
              k.document_key == v.document_key and
              k.latest_document_revision == v.latest_document_revision,
          update: [set: [confirmed_revision: v.latest_document_revision]]
        ),
        []
      )

    if count == length(versions) do
      confirm_deletions(keys)
      {:ok, count}
    else
      {:error, :stale_interaction_progress}
    end
  end

  defp confirm_deletions(keys) do
    Enum.each(keys, fn key ->
      if key.deleted do
        Repo.update_all(
          from(d in DeletionDelivery,
            where:
              d.provider == ^key.provider and d.index_name == ^key.index_name and
                d.document_key == ^key.document_key and
                d.delete_revision <= ^key.latest_document_revision and d.state != :confirmed
          ),
          set: [state: :confirmed, updated_at: DateTime.utc_now(:second)]
        )
      end
    end)
  end

  defp ticket_repair(claim) do
    Repo.transact_result(fn ->
      with {:ok, current} <- InteractionProgress.lock(claim),
           {:ok, _} <- InteractionWork.check_progress([{claim, current}]),
           {:ok, _} <- refresh_ticket_source(current),
           {:ok, :confirmed} <- InteractionProgress.confirm(claim, current.requested) do
        {:ok, :delivered}
      end
    end)
  end

  defp refresh_ticket_source(%{target_type: "article", target_ref: ref}) do
    case Repo.get(CMS.Model.Article, ref) do
      %CMS.Model.Article{thread: thread} = article
      when thread in [:post, :blog, :changelog, :doc] ->
        enqueue_ticket_repair(article)

      _ ->
        {:ok, :pass}
    end
  end

  defp refresh_ticket_source(%{target_type: "comment", target_ref: ref}) do
    case Repo.get(CMS.Model.Comment, String.to_integer(ref)) do
      %CMS.Model.Comment{} = comment -> enqueue_ticket_repair(comment)
      nil -> {:ok, :pass}
    end
  end

  defp enqueue_ticket_repair(source) do
    CMS.Tickets.InteractionIntents.source_changed(
      source,
      nil,
      Ecto.UUID.generate(),
      {:frozen, nil}
    )
  end

  defp cache_group([first | _] = claims) do
    ticket_claim = Enum.find(claims, first, &(&1.type == "upvote"))

    delivery =
      safely(fn ->
        with {:ok, parent} <- cache_parent(first),
             {:ok, _} <- purge_article_paths(parent, first.target_type) do
          purge_ticket_sources(ticket_claim, parent)
        end
      end)

    Enum.map(claims, fn claim ->
      result =
        case delivery do
          {:ok, _} -> safely(fn -> confirm_cache(claim) end)
          error -> error
        end

      finish(claim, result)
    end)
  end

  defp cache_parent(%{target_type: "article", target_ref: id}) do
    {:ok, Repo.get(CMS.Model.Article, id)}
  end

  defp cache_parent(%{target_type: "comment", target_ref: ref}) do
    {:ok,
     Repo.one(
       from(c in CMS.Model.Comment,
         join: a in CMS.Model.Article,
         on: a.id == c.article_id,
         where: c.id == ^String.to_integer(ref),
         select: a
       )
     )}
  end

  defp purge_article_paths(nil, _type), do: {:ok, :terminated}

  defp purge_article_paths(article, type) do
    event = if type == "comment", do: :comments_content_changed, else: :article_content_changed

    targets =
      Repo.all(
        from(b in CMS.Model.ArticleBinding,
          join: c in CMS.Model.Community,
          on: c.id == b.community_id,
          where: b.article_id == ^article.id and b.inner_id > 0,
          select: %{community: c.slug, thread: b.thread, inner_id: b.inner_id}
        )
      )

    with {:ok, tags} <-
           Enum.reduce_while(targets, {:ok, []}, fn target, {:ok, tags} ->
             case PublicCache.scope_tags(event, target) do
               {:ok, next} -> {:cont, {:ok, next ++ tags}}
               {:error, _} = error -> {:halt, error}
             end
           end) do
      tags
      |> Enum.uniq()
      |> Enum.chunk_every(PublicCache.max_tags_per_request())
      |> Enum.reduce_while({:ok, :pass}, fn batch, _ ->
        case PublicCache.purge_tags(batch) do
          {:ok, _} = success -> {:cont, success}
          {:error, _} = error -> {:halt, error}
        end
      end)
    end
  end

  defp purge_ticket_sources(%{target_type: "article", type: "upvote"}, %CMS.Model.Article{
         thread: thread,
         id: id
       })
       when thread in [:post, :blog, :changelog, :doc] do
    CMS.Tickets.Cache.purge_post(id)
  end

  defp purge_ticket_sources(
         %{target_type: "comment", type: "upvote", target_ref: ref},
         %CMS.Model.Article{}
       ) do
    CMS.Tickets.Cache.purge_comment(String.to_integer(ref))
  end

  defp purge_ticket_sources(_claim, _parent), do: {:ok, :pass}

  defp confirm_cache(claim) do
    with {:ok, _} <- InteractionWork.check_progress([{claim, claim}]) do
      confirm(claim, claim.requested)
    end
  end

  defp confirm(claim, generation) do
    InteractionProgress.confirm(claim, generation)
  end

  defp reconcile(claim) do
    now = DateTime.utc_now(:second)

    query =
      from(p in ConsumerProgress,
        where: p.id == ^claim.id and p.status != :terminated,
        update: [
          inc: [requested: 1],
          set: [oldest_pending_at: coalesce(p.oldest_pending_at, ^now), updated_at: ^now]
        ]
      )

    Repo.update_all(query, [])
    {:ok, :reconcile_scheduled}
  end

  defp failure_code(reason) when is_atom(reason), do: reason
  defp failure_code(_), do: :external_delivery_failed
end
