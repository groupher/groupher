defmodule GroupherServer.CMS.ArticleStats do
  @moduledoc """
  Combines comment and view statistics with the persisted interaction owners.
  Public snapshots read ArticleStats and ReactionStats in one query.
  Each writer advances its own revision and snapshot time.

      ArticleStats + ReactionStats -> public ArticleStats snapshot
  """

  import Ecto.Query

  alias GroupherServer.{CMS, Repo}
  alias CMS.Artiment.{Matcher, Threads}
  alias CMS.Articles.{Bindings, Pagination}
  alias CMS.Articles.ErrorCat, as: ArticleErrorCat
  alias CMS.FrontDesk
  alias CMS.Interactions.Model.ReactionStats

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticleStats,
    Community,
    Embeds
  }

  @article_threads Threads.article_enums()
  @article_emotions CMS.Artiment.Config.emotions() -- [:upvote, :collect]
  @conflict_target [:thread, :article_id]

  @doc """
  Reads one fully located public ArticleStats result for a canonical Article.

  This is the shared post-commit read contract used by owning command result
  builders. It preserves the revision and snapshot observed by ArticleStats and
  never synthesizes a missing projection row. Cache misses preserve the stored
  participant snapshots so command responses do not enqueue profile refresh jobs.
  """
  @spec for_article(struct(), Community.t()) :: {:ok, map()} | {:error, term()}
  def for_article(%Article{id: id, thread: thread}, %Community{id: community_id}) do
    query =
      from(binding in ArticleBinding,
        as: :binding,
        join: community in Community,
        as: :community,
        on: community.id == binding.community_id,
        left_join: stats in ArticleStats,
        as: :article_stats,
        on: stats.article_id == binding.article_id and stats.thread == ^thread,
        where: binding.article_id == ^id and binding.community_id == ^community_id
      )
      |> snapshot_query([id], :report_repair)
      |> select_merge([binding: binding, community: community], %{
        inner_id: binding.inner_id,
        community: community.slug
      })

    case Repo.one(query) do
      nil ->
        {:error, ArticleErrorCat.binding_not_found()}

      %{inner_id: inner_id} when not is_integer(inner_id) ->
        {:error, CMS.ErrorCat.command_result_unavailable()}

      %{stats: nil} ->
        {:error, ArticleErrorCat.projection_not_updated()}

      %{stats_pending_repair: true} ->
        {:error, ArticleErrorCat.projection_not_updated()}

      row ->
        stats =
          row
          |> normalize()
          |> CMS.ShadowSync.refresh_article(mode: :cached_only)
          |> Map.merge(%{community: row.community, inner_id: row.inner_id})

        {:ok, stats}
    end
  end

  def for_article(_article, _community), do: {:error, ArticleErrorCat.binding_context_required()}

  @doc "Reads stats for a confirmed Post comment using its already scoped path and stored member previews."
  @spec for_post_comment_result(Article.t()) :: {:ok, map()} | {:error, term()}
  def for_post_comment_result(%Article{
        id: id,
        thread: :post,
        inner_id: inner_id,
        community: %Community{slug: slug}
      })
      when is_integer(inner_id) and is_binary(slug) do
    case Repo.one(snapshot_query(:post, [id])) do
      nil ->
        {:error, CMS.ErrorCat.command_result_unavailable()}

      row ->
        stats = normalize(row)

        {:ok,
         %{
           stats
           | comments_participants:
               Enum.map(stats.comments_participants || [], &Embeds.User.normalize/1)
         }
         |> Map.merge(%{community: slug, inner_id: inner_id})}
    end
  end

  def for_post_comment_result(_article), do: {:error, ArticleErrorCat.binding_context_required()}

  @doc "Creates the zero-valued public row on first publish without overwriting an existing row."
  @spec initialize(struct()) :: {:ok, :pass} | {:error, term()}
  def initialize(article) when is_struct(article) do
    initialize_batch([article])
  end

  @doc "按文章身份批量初始化首次发布统计，保留已有计数和修订。"
  @spec initialize_batch([Article.t()]) :: {:ok, :pass} | {:error, term()}
  def initialize_batch([]), do: {:ok, :pass}

  def initialize_batch(articles) when is_list(articles) do
    with {:ok, rows} <- initial_rows(articles) do
      Repo.insert_all(ArticleStats, Enum.sort_by(rows, &{&1.thread, &1.article_id}),
        on_conflict: :nothing,
        conflict_target: @conflict_target
      )

      {:ok, :pass}
    end
  end

  defp initial_rows(articles) do
    Enum.reduce_while(articles, {:ok, []}, fn article, {:ok, rows} ->
      case article_thread(article) do
        {:ok, thread} ->
          row = %{
            thread: thread,
            article_id: article.id,
            comments_revision: 1,
            comments_participants: []
          }

          {:cont, {:ok, [row | rows]}}

        {:error, _} = error ->
          {:halt, error}
      end
    end)
  end

  @doc "Atomically increments the ViewTracker-owned counter and returns the complete row."
  @spec increment_views(atom(), Ecto.UUID.t()) :: {:ok, map()} | {:error, term()}
  def increment_views(thread, article_id)
      when thread in @article_threads and is_binary(article_id) do
    conflict_query =
      from(stats in ArticleStats,
        update: [
          inc: [views: 1, views_revision: 1],
          set: [
            snapshot_at: fragment("date_trunc('second', clock_timestamp())"),
            updated_at: fragment("date_trunc('second', clock_timestamp())")
          ]
        ]
      )

    case Repo.insert_all(
           ArticleStats,
           [%{thread: thread, article_id: article_id, views: 1, views_revision: 1}],
           on_conflict: conflict_query,
           conflict_target: @conflict_target,
           returning: true
         ) do
      {1, [_stats]} -> fetch(thread, article_id)
      _ -> {:error, :article_stats_not_updated}
    end
  end

  @doc "Recomputes counts in the interaction owner rows and advances the interaction revision."
  defdelegate rebuild_interaction_fields(article),
    to: CMS.Interactions.Projection,
    as: :rebuild_counts

  @doc "Removes public comment and view statistics during permanent Article deletion."
  @spec delete(atom(), Ecto.UUID.t()) :: {:ok, :pass}
  def delete(thread, article_id)
      when thread in @article_threads and is_binary(article_id) do
    Repo.delete_all(
      from(stats in ArticleStats,
        where: stats.thread == ^thread and stats.article_id == ^article_id
      )
    )

    {:ok, :pass}
  end

  @doc "Reads the persisted count fields needed by search, without profile refresh."
  def search_counts(thread, article_id) when thread in @article_threads do
    case Repo.one(
           from(stats in ArticleStats,
             left_join: upvote in CMS.Interactions.Model.ReactionStats,
             on:
               upvote.article_id == stats.article_id and upvote.type == "upvote" and
                 upvote.emotion == "fixed",
             left_join: fence in CMS.Interactions.Model.StatsPublicationFence,
             on:
               fence.target_type == "article" and
                 fence.target_ref == type(stats.article_id, :string) and fence.type == "upvote" and
                 fence.emotion == "fixed",
             where: stats.thread == ^thread and stats.article_id == ^article_id,
             where:
               is_nil(fence.id) or
                 (not fence.repair_required and
                    (fence.latest_revision == 0 or not is_nil(upvote.id))),
             select: %{
               upvotes_count: coalesce(upvote.count, 0),
               comments_count: stats.comments_count
             }
           )
         ) do
      nil -> {:error, ArticleErrorCat.projection_not_updated()}
      counts -> {:ok, counts}
    end
  end

  @doc "Returns one complete row by stable Article identity."
  @spec fetch(atom(), Ecto.UUID.t()) :: {:ok, map()} | {:error, :article_stats_not_found}
  def fetch(thread, article_id) when thread in @article_threads and is_binary(article_id) do
    case Map.get(load_snapshots(thread, [article_id]), article_id) do
      nil -> {:error, :article_stats_not_found}
      stats -> {:ok, stats}
    end
  end

  @doc "Reads stored members for response assembly; the final page refresh owns profile IO."
  @spec comment_participants(atom(), Ecto.UUID.t()) :: {:ok, list()} | {:error, atom()}
  def comment_participants(thread, article_id) when thread in @article_threads do
    query =
      from(stats in ArticleStats,
        where: stats.thread == ^thread and stats.article_id == ^article_id,
        select: stats.comments_participants
      )

    case Repo.one(query) do
      nil -> {:error, :article_stats_not_found}
      members -> {:ok, members}
    end
  end

  @doc "Returns projection rows keyed by `{thread, article_id}`."
  @spec for_articles(atom(), [struct()]) :: map()
  def for_articles(thread, articles) when thread in @article_threads and is_list(articles) do
    for_articles(thread, articles, [])
  end

  defp for_articles(thread, articles, opts)
       when thread in @article_threads and is_list(articles) do
    ids = Enum.map(articles, & &1.id)

    thread
    |> load_snapshots(ids, opts)
    |> Map.new(fn {article_id, stats} -> {{thread, article_id}, stats} end)
  end

  @doc "Reads public ArticleStats for one Community/thread batch."
  @spec read_public(String.t(), atom(), [String.t() | integer()]) ::
          {:ok, [map()]} | {:error, term()}
  def read_public(community_ref, thread, inner_ids)
      when is_binary(community_ref) and is_atom(thread) and is_list(inner_ids) do
    read_for_viewer(community_ref, thread, inner_ids, nil)
  end

  @doc "按当前读取者的社区及文章 Gate 批量回读统计。"
  def read_for_viewer(community_ref, thread, inner_ids, viewer)
      when is_binary(community_ref) and is_atom(thread) and is_list(inner_ids) do
    with {:ok, inner_ids} <- normalize_inner_ids(inner_ids),
         {:ok, stats} <- read_visible_batch(community_ref, thread, inner_ids, viewer) do
      {:ok, stats}
    else
      {:error, _} = error -> error
    end
  end

  @doc "Builds ArticleStats for Articles already authorized by their caller's scope."
  @spec for_public_articles(atom(), [struct()], String.t() | nil) ::
          %{optional({atom(), integer()}) => map()} | {:error, term()}
  def for_public_articles(thread, articles, community_ref \\ nil)
      when is_atom(thread) and is_list(articles) do
    for_public_articles(thread, articles, community_ref, [])
  end

  defp for_public_articles(thread, articles, community_ref, opts) do
    articles = preload_stats_communities(articles, community_ref)
    stats_by_article_id = for_articles(thread, articles, opts)

    with {:ok, _} <- ensure_stats_rows(articles, stats_by_article_id, thread) do
      Map.new(articles, fn article ->
        stats = Map.fetch!(stats_by_article_id, {thread, article.id})
        community = community_ref || article_binding_slug(article)

        {{thread, article.id}, Map.put(stats, :community, community)}
      end)
    end
  end

  defp read_visible_batch(_community_ref, _thread, [], _viewer), do: {:ok, []}

  defp read_visible_batch(community_ref, thread, inner_ids, viewer) do
    case FrontDesk.community(community_ref, viewer, []) do
      {:ok, %Community{id: community_id}} ->
        public_binding_ids = Pagination.public_binding_ids(thread, viewer)

        rows =
          Article
          |> join(:inner, [article], binding in ArticleBinding,
            on: binding.article_id == article.id
          )
          |> where(
            [article, binding],
            article.thread == ^thread and binding.community_id == ^community_id and
              binding.inner_id in ^inner_ids and binding.id in subquery(public_binding_ids)
          )
          |> select([article, binding], %{article: article, inner_id: binding.inner_id})
          |> Repo.all()

        articles = Enum.map(rows, & &1.article)
        stats_by_article_id = for_articles(thread, articles)

        with {:ok, _} <- ensure_stats_rows(articles, stats_by_article_id, thread) do
          stats_by_inner_id =
            Map.new(rows, fn %{article: article, inner_id: inner_id} ->
              stats = Map.fetch!(stats_by_article_id, {thread, article.id})

              {to_string(inner_id),
               Map.merge(stats, %{
                 community: community_ref,
                 thread: thread,
                 inner_id: inner_id
               })}
            end)

          {:ok,
           Enum.flat_map(inner_ids, fn inner_id ->
             case Map.fetch(stats_by_inner_id, to_string(inner_id)) do
               {:ok, stats} -> [stats]
               :error -> []
             end
           end)}
        end

      {:error, _} = error ->
        error
    end
  end

  defp normalize_inner_ids(inner_ids) do
    normalized =
      Enum.reduce_while(inner_ids, {:ok, []}, fn value, {:ok, acc} ->
        case Integer.parse(to_string(value)) do
          {id, ""} when id > 0 -> {:cont, {:ok, [id | acc]}}
          _ -> {:halt, :error}
        end
      end)

    case normalized do
      {:ok, ids} ->
        ids = ids |> Enum.uniq() |> Enum.reverse()

        if length(ids) <= 100 do
          {:ok, ids}
        else
          {:error, ArticleErrorCat.article_not_found("too many article ids")}
        end

      :error ->
        {:error, ArticleErrorCat.article_not_found("invalid article ids")}
    end
  end

  defp ensure_stats_rows(articles, stats_by_article_id, thread) do
    if Enum.all?(articles, &Map.has_key?(stats_by_article_id, {thread, &1.id})) do
      {:ok, :pass}
    else
      {:error, ArticleErrorCat.projection_not_updated()}
    end
  end

  defp article_binding_slug(article) do
    case Bindings.get(article, Map.get(article, :community)) do
      {:ok, %{community: community}} -> community.slug
      _ -> nil
    end
  end

  defp preload_stats_communities(articles, community_ref) when is_binary(community_ref) do
    articles
  end

  defp preload_stats_communities(articles, _community_ref) do
    articles
  end

  defp load_snapshots(thread, article_ids, opts \\ [])

  defp load_snapshots(_thread, [], _opts), do: %{}

  defp load_snapshots(thread, article_ids, opts) do
    thread
    |> snapshot_query(article_ids)
    |> Repo.all()
    |> Enum.map(&normalize/1)
    |> CMS.ShadowSync.refresh_articles(opts)
    |> Map.new(&{&1.article_id, &1})
  end

  defp snapshot_query(thread, article_ids) do
    query =
      from(stats in ArticleStats,
        as: :article_stats,
        where: stats.thread == ^thread and stats.article_id in ^article_ids
      )

    snapshot_query(query, article_ids, :filter_repair)
  end

  defp snapshot_query(query, article_ids, repair_mode) do
    emotion_rows =
      from(e in ReactionStats,
        where: e.article_id in ^article_ids and e.type == "emotion",
        group_by: e.article_id,
        select: %{
          article_id: e.article_id,
          emotion_counts:
            fragment(
              "jsonb_agg(jsonb_build_object('type', ?, 'count', ?) ORDER BY ? DESC, ? ASC)",
              e.emotion,
              e.count,
              e.count,
              e.emotion
            ),
          published_at: max(e.published_at),
          revision: type(sum(e.revision), :integer)
        }
      )

    repair =
      from(f in CMS.Interactions.Model.StatsPublicationFence,
        left_join: r in ReactionStats,
        on:
          r.article_id == parent_as(:article_stats).article_id and r.type == f.type and
            r.emotion == f.emotion,
        where:
          f.target_type == "article" and
            f.target_ref == type(parent_as(:article_stats).article_id, :string) and
            (f.repair_required or (f.latest_revision > 0 and is_nil(r.id))),
        select: 1
      )

    query =
      from([article_stats: stats] in query,
        left_join: upvote in ReactionStats,
        on:
          upvote.article_id == stats.article_id and upvote.type == "upvote" and
            upvote.emotion == "fixed",
        left_join: collect in ReactionStats,
        on:
          collect.article_id == stats.article_id and collect.type == "collect" and
            collect.emotion == "fixed",
        left_join: emotions in subquery(emotion_rows),
        on: emotions.article_id == stats.article_id,
        select: %{
          stats: stats,
          upvotes_count: coalesce(upvote.count, 0),
          collects_count: coalesce(collect.count, 0),
          interaction_revision:
            coalesce(upvote.revision, 0) + coalesce(collect.revision, 0) +
              coalesce(emotions.revision, 0),
          snapshot_at:
            type(
              fragment(
                "greatest(?, ?, ?, ?)",
                stats.snapshot_at,
                upvote.published_at,
                collect.published_at,
                emotions.published_at
              ),
              :utc_datetime
            ),
          emotion_counts: fragment("COALESCE(?, '[]'::jsonb)", emotions.emotion_counts)
        }
      )

    case repair_mode do
      :filter_repair -> where(query, not exists(subquery(repair)))
      :report_repair -> select_merge(query, %{stats_pending_repair: exists(subquery(repair))})
    end
  end

  defp article_thread(article) do
    with {:ok, %{artiment: thread}} <- Matcher.match_interaction(article),
         true <- thread in @article_threads do
      {:ok, thread}
    else
      false -> {:error, :unsupported_article_thread}
      {:error, _reason} = error -> error
    end
  end

  defp normalize(%{stats: stats} = snapshot) do
    %{
      thread: stats.thread,
      article_id: stats.article_id,
      views: stats.views,
      views_revision: stats.views_revision,
      upvotes_count: snapshot.upvotes_count,
      comments_count: stats.comments_count,
      collects_count: snapshot.collects_count,
      comments_participants_count: stats.comments_participants_count,
      comments_participants: stats.comments_participants,
      interaction_revision: snapshot.interaction_revision,
      comments_revision: stats.comments_revision,
      emotion_counts: normalize_emotion_counts(snapshot.emotion_counts),
      snapshot_at: snapshot.snapshot_at
    }
  end

  defp normalize_emotion_counts(counts) when is_list(counts) do
    counts
    |> Enum.map(fn count ->
      type = Map.get(count, "type") || Map.get(count, :type)
      value = Map.get(count, "count") || Map.get(count, :count)

      %{type: atomize_emotion(type), count: normalize_non_negative(value)}
    end)
    |> Enum.reject(&is_nil(&1.type))
  end

  defp normalize_emotion_counts(_counts), do: []

  defp normalize_non_negative(value) when is_integer(value) and value >= 0, do: value
  defp normalize_non_negative(_value), do: 0

  defp atomize_emotion(value) when is_atom(value), do: if(value in @article_emotions, do: value)

  defp atomize_emotion(value) when is_binary(value) do
    Enum.find(@article_emotions, &(Atom.to_string(&1) == value))
  end

  defp atomize_emotion(_value), do: nil
end
