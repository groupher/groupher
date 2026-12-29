defmodule GroupherServer.CMS.Interactions.Projection.Query do
  @moduledoc """
  Reads batched, derived Interaction state without loading reaction fact rows.

  Anonymous reads deliberately compile no bitmap membership expressions.

      Projection -> Query -> DefaultViewerState + projection rows
  """

  alias GroupherServer.{Accounts, CMS}

  alias Accounts.Model.User
  alias CMS.{Artiment.Matcher, EmotionFormatter}
  alias CMS.Interactions.{Config, DefaultViewerState, ErrorCat, Projection}

  alias CMS.Model.Embeds
  alias CMS.Interactions.Projection.AsyncRead

  @article_threads Config.article_threads()
  @supported_threads [:comment | @article_threads]

  @doc """
  Returns Interaction read state for one Artiment.

  ## Examples

      Projection.Query.viewer_state(article, viewer)

  """
  @spec viewer_state(struct(), User.t() | nil, keyword()) :: map() | {:error, term()}
  def viewer_state(artiment, viewer, opts \\ []) do
    with {:ok, %{artiment: type} = info} <- Matcher.match_interaction(artiment),
         target_id when is_integer(target_id) or is_binary(target_id) <- Map.get(artiment, :id),
         state when is_map(state) <-
           info
           |> viewer_rows(type, [target_id], viewer, opts)
           |> Map.get(target_id),
         false <- Map.get(state, :stats_pending_repair, false) do
      build(state, type, opts)
    else
      true -> {:error, ErrorCat.projection_not_updated()}
      {:error, _reason} = error -> error
      _ -> {:error, ErrorCat.unsupported_artiment()}
    end
  end

  @doc "Reads the current Article command viewer state and published versions in one snapshot."
  def article_command_state(%{id: id, thread: thread}, %User{} = viewer)
      when thread in @article_threads do
    rows = AsyncRead.article_command_rows(id, thread, viewer)
    dimensions = Map.new(rows, &{{&1.type, &1.emotion}, &1})

    with false <- Enum.any?(rows, & &1.stats_pending_repair),
         %{{"upvote", "fixed"} => upvote, {"collect", "fixed"} => collect} <- dimensions do
      emotions =
        Enum.map(Config.emotions(), fn emotion ->
          row = Map.fetch!(dimensions, {"emotion", Atom.to_string(emotion)})

          %{
            emotion: emotion,
            count: row.count,
            stats_revision: row.revision,
            viewer_has_reacted: row.viewer_has_reacted,
            published_viewer_has_reacted: row.published_viewer_has_reacted
          }
        end)

      {:ok,
       %{
         interaction_revision: upvote.revision,
         upvotes_count: upvote.count,
         viewer_has_upvoted: upvote.viewer_has_reacted,
         published_viewer_has_upvoted: upvote.published_viewer_has_reacted,
         collect_revision: collect.revision,
         collects_count: collect.count,
         viewer_has_collected: collect.viewer_has_reacted,
         published_viewer_has_collected: collect.published_viewer_has_reacted,
         emotions: emotions,
         viewer_emotion: Enum.find_value(emotions, &if(&1.viewer_has_reacted, do: &1.emotion))
       }}
    else
      _ -> {:error, ErrorCat.projection_not_updated()}
    end
  end

  @doc """
  Returns batched Interaction states keyed by Artiment identity.

  ## Examples

      Projection.Query.viewer_states([article, comment], viewer)

  """
  @spec viewer_states([struct()], User.t() | nil, keyword()) :: map() | {:error, term()}
  def viewer_states(artiments, viewer, opts \\ []) when is_list(artiments) do
    with {:ok, typed_artiments} <- match_all(artiments) do
      typed_artiments
      |> Enum.group_by(
        fn {type, artiment} ->
          {:ok, info} = Matcher.match_interaction(artiment)
          {type, info.foreign_key}
        end,
        &elem(&1, 1)
      )
      |> Enum.reduce_while(%{}, fn {{type, _identity}, entries}, acc ->
        ids = Enum.map(entries, & &1.id)
        {:ok, info} = entries |> hd() |> Matcher.match_interaction()
        rows = viewer_rows(info, type, ids, viewer, opts)

        if Enum.any?(rows, fn {_id, state} -> Map.get(state, :stats_pending_repair, false) end) do
          {:halt, {:error, ErrorCat.projection_not_updated()}}
        else
          states =
            Enum.reduce(entries, acc, fn artiment, states ->
              Map.put(
                states,
                {type, artiment.id},
                build(Map.fetch!(rows, artiment.id), type, opts)
              )
            end)

          {:cont, states}
        end
      end)
    end
  end

  @doc """
  Resolves public Article paths and returns the ordered private Interaction
  projection used to reconcile confirmed writes.

  Invalid or non-visible paths are omitted by the Article path reader.
  """
  @spec article_states_for_paths([map()], User.t(), keyword()) ::
          {:ok, [map()]} | {:error, term()}
  def article_states_for_paths(paths, %User{} = viewer, opts \\ []) when is_list(paths) do
    with {:ok, articles} <- CMS.FrontDesk.article(paths),
         states when is_map(states) <-
           viewer_states(articles, viewer, opts) do
      {:ok,
       Enum.map(articles, fn article ->
         {:ok, %{artiment: type}} = Matcher.match_interaction(article)
         state = Map.fetch!(states, {type, article.id})

         Projection.article_state(
           %{
             community: article.community.slug,
             thread: article.thread,
             inner_id: article.inner_id
           },
           state
         )
       end)}
    end
  end

  @doc "Reads one persisted member preview after resolving its public Article or Comment path through Gate."
  def member_preview(article_path, comment_inner_id, type, emotion, viewer) do
    resource =
      if is_nil(comment_inner_id) do
        CMS.FrontDesk.article(article_path, viewer)
      else
        CMS.FrontDesk.Comment.read(
          %{article: article_path, inner_id: comment_inner_id},
          viewer,
          []
        )
      end

    with {:ok, target} <- resource,
         {:ok, %{artiment: thread}} <- Matcher.match_interaction(target),
         {:ok, {kind, dimension}} <- preview_dimension(thread, type, emotion),
         target_type = if(thread == :comment, do: "comment", else: "article"),
         preview when is_map(preview) <-
           AsyncRead.member_preview(target_type, kind, dimension, target.id) do
      {:ok, preview}
    else
      {:error, _reason} = error -> error
      _ -> {:error, ErrorCat.unsupported_artiment()}
    end
  end

  defp preview_dimension(thread, :upvote, nil) when thread in @supported_threads do
    {:ok, {"upvote", "fixed"}}
  end

  defp preview_dimension(thread, :collect, nil) when thread in @article_threads do
    {:ok, {"collect", "fixed"}}
  end

  defp preview_dimension(thread, :emotion, emotion) when thread in @supported_threads do
    vocabulary = if thread == :comment, do: Config.comment_emotions(), else: Config.emotions()

    if emotion in vocabulary do
      {:ok, {"emotion", Atom.to_string(emotion)}}
    else
      {:error, ErrorCat.unknown_emotion()}
    end
  end

  defp preview_dimension(_thread, _type, _emotion), do: {:error, ErrorCat.unsupported_artiment()}

  @doc "Returns public presentation state without viewer bitmap membership checks."
  @spec public_state(struct(), keyword()) :: map() | {:error, term()}
  def public_state(artiment, opts \\ []), do: viewer_state(artiment, nil, opts)

  @doc "Returns batched public presentation state without viewer bitmap membership checks."
  @spec public_states([struct()], keyword()) :: map() | {:error, term()}
  def public_states(artiments, opts \\ []), do: viewer_states(artiments, nil, opts)

  @doc "批量读取文章列表的点赞头像、版本和待刷新状态。"
  def article_upvote_previews(thread, ids) when thread in @article_threads and is_list(ids) do
    rows = AsyncRead.states(ids, nil)

    {:ok,
     Map.new(ids, fn id ->
       row = Map.get(rows, id, %{})

       {id,
        %{
          latest_upvoted_users: value(row, :latest_upvoted_users, []),
          upvote_preview_revision: value(row, :upvote_preview_revision, 0),
          upvote_preview_pending: value(row, :upvote_preview_pending, false)
        }}
     end)}
  end

  @doc """
  Returns fixed reaction counts keyed by Artiment identity.

  ## Examples

      Projection.Query.counts([article, comment])

  """
  @spec counts([struct()]) :: map() | {:error, term()}
  def counts(artiments) when is_list(artiments) do
    with {:ok, typed_artiments} <- match_all(artiments) do
      typed_artiments
      |> Enum.group_by(
        fn {type, artiment} ->
          {:ok, info} = Matcher.match_interaction(artiment)
          {type, info.foreign_key}
        end,
        &elem(&1, 1)
      )
      |> Enum.reduce(%{}, fn {{type, _identity}, entries}, acc ->
        ids = Enum.map(entries, & &1.id)
        projection_type = if type == :comment, do: :comment, else: :article
        {:ok, info} = entries |> hd() |> Matcher.match_interaction()

        emotion_values =
          emotion_stats_by_target(info, ids, nil, projection_type)

        info
        |> fixed_counts_for(ids)
        |> Enum.reduce(acc, fn {id, values}, counts_by_artiment ->
          emotion_counts =
            emotion_values
            |> Map.get(id, %{})
            |> EmotionFormatter.counts(projection_type)

          Map.put(
            counts_by_artiment,
            {type, id},
            Map.put(values, :emotion_counts, emotion_counts)
          )
        end)
      end)
    end
  end

  defp viewer_rows(info, thread, target_ids, viewer, _opts)
       when thread in @supported_threads and is_list(target_ids) do
    target_ids = Enum.uniq(target_ids)
    projection_type = if thread == :comment, do: :comment, else: :article
    fixed_by_target = fixed_stats_by_target(info, target_ids, viewer)
    emotions_by_target = emotion_stats_by_target(info, target_ids, viewer, projection_type)

    Map.new(target_ids, fn target_id ->
      state =
        info
        |> empty_state()
        |> Map.merge(Map.get(fixed_by_target, target_id, %{}))
        |> Map.put(:emotions, Map.get(emotions_by_target, target_id, %{}))
        |> Map.update(
          :stats_pending_repair,
          false,
          &(&1 or get_in(emotions_by_target, [target_id, :stats_pending_repair]) == true)
        )

      {target_id, state}
    end)
  end

  defp match_all(artiments) do
    Enum.reduce_while(artiments, {:ok, []}, fn artiment, {:ok, acc} ->
      case Matcher.match_interaction(artiment) do
        {:ok, %{artiment: type}} -> {:cont, {:ok, [{type, artiment} | acc]}}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, typed_artiments} -> {:ok, Enum.reverse(typed_artiments)}
      {:error, _reason} = error -> error
    end
  end

  defp build(state, :comment, _opts) do
    DefaultViewerState.comment()
    |> Map.merge(%{
      upvotes_count: value(state, :upvotes_count, 0),
      upvote_revision: value(state, :interaction_revision, 0),
      emotion_stats_revision: get_in(state, [:emotions, :revision_total]) || 0,
      is_article_author_upvoted: value(state, :is_article_author_upvoted, false),
      interaction_revision:
        value(state, :interaction_revision, 0) +
          (get_in(state, [:emotions, :revision_total]) || 0),
      latest_upvoted_users:
        Enum.map(value(state, :latest_upvoted_users, []), &Embeds.User.normalize/1),
      upvote_preview_revision: value(state, :upvote_preview_revision, 0),
      upvote_preview_pending: value(state, :upvote_preview_pending, false),
      emotions: emotions(state, :comment),
      viewer_has_upvoted: value(state, :viewer_has_upvoted, false),
      published_viewer_has_upvoted: value(state, :published_viewer_has_upvoted, false)
    })
  end

  defp build(state, type, _opts) when type in @article_threads do
    DefaultViewerState.article()
    |> Map.merge(%{
      upvotes_count: value(state, :upvotes_count, 0),
      interaction_revision: value(state, :interaction_revision, 0),
      collects_count: value(state, :collects_count, 0),
      collect_revision: value(state, :collect_revision, 0),
      published_viewer_has_collected: value(state, :published_viewer_has_collected, false),
      latest_upvoted_users:
        Enum.map(value(state, :latest_upvoted_users, []), &Embeds.User.normalize/1),
      upvote_preview_revision: value(state, :upvote_preview_revision, 0),
      upvote_preview_pending: value(state, :upvote_preview_pending, false),
      latest_collected_users:
        Enum.map(value(state, :latest_collected_users, []), &Embeds.User.normalize/1),
      collect_preview_revision: value(state, :collect_preview_revision, 0),
      collect_preview_pending: value(state, :collect_preview_pending, false),
      emotions: emotions(state, :article),
      viewer_has_upvoted: value(state, :viewer_has_upvoted, false),
      published_viewer_has_upvoted:
        Map.get(state, :published_viewer_has_upvoted, value(state, :viewer_has_upvoted, false)),
      viewer_has_collected: value(state, :viewer_has_collected, false),
      viewer_emotion: viewer_emotion(state, :article)
    })
  end

  defp viewer_emotion(state, projection_type) do
    state
    |> emotions(projection_type)
    |> Enum.find_value(fn emotion ->
      if emotion.viewer_has_reacted, do: emotion.emotion
    end)
  end

  defp emotions(state, projection_type) do
    values = value(state, :emotions, %{})

    projection_type
    |> DefaultViewerState.emotions()
    |> Enum.map(fn default ->
      emotion = default.emotion

      Map.merge(default, %{
        count: value(values, :"#{emotion}_count", 0),
        stats_revision: value(values, :"#{emotion}_stats_revision", 0),
        latest_users:
          Enum.map(value(values, :"latest_#{emotion}_users", []), &Embeds.User.normalize/1),
        preview_revision: value(values, :"#{emotion}_preview_revision", 0),
        preview_pending: value(values, :"#{emotion}_preview_pending", false),
        viewer_has_reacted: value(values, :"viewer_has_#{emotion}ed", false),
        published_viewer_has_reacted: value(values, :"published_viewer_has_#{emotion}ed", false)
      })
    end)
  end

  defp fixed_counts_for(info, ids), do: fixed_stats_by_target(info, ids, nil)

  defp fixed_stats_by_target(info, ids, viewer) do
    target_type = if info.artiment == :comment, do: "comment", else: "article"
    upvotes = AsyncRead.dimension_states(target_type, "upvote", "fixed", ids, viewer)

    collects =
      if info.collection?,
        do: AsyncRead.dimension_states(target_type, "collect", "fixed", ids, viewer),
        else: %{}

    Map.new(ids, fn id ->
      upvote = Map.fetch!(upvotes, id)
      collect = Map.get(collects, id, %{})

      {id,
       %{
         target_id: id,
         upvotes_count: upvote.count,
         interaction_revision: upvote.revision,
         latest_upvoted_users: upvote.members,
         upvote_preview_revision: upvote.preview_revision,
         upvote_preview_pending: upvote.preview_pending,
         viewer_has_upvoted: upvote.viewer_has_reacted,
         published_viewer_has_upvoted: upvote.published_viewer_has_reacted,
         is_article_author_upvoted: Map.get(upvote, :article_author_has_upvoted, false),
         collects_count: value(collect, :count, 0),
         collect_revision: value(collect, :revision, 0),
         published_viewer_has_collected: value(collect, :published_viewer_has_reacted, false),
         latest_collected_users: value(collect, :members, []),
         collect_preview_revision: value(collect, :preview_revision, 0),
         collect_preview_pending: value(collect, :preview_pending, false),
         viewer_has_collected: value(collect, :viewer_has_reacted, false),
         stats_pending_repair:
           upvote.stats_pending_repair or value(collect, :stats_pending_repair, false)
       }}
    end)
  end

  defp emotion_stats_by_target(_info, ids, viewer, type) do
    vocabulary = if type == :comment, do: Config.comment_emotions(), else: Config.emotions()

    rows =
      AsyncRead.emotion_states(
        Atom.to_string(type),
        Enum.map(vocabulary, &Atom.to_string/1),
        ids,
        viewer
      )

    Enum.reduce(rows, %{}, fn row, states ->
      emotion = String.to_existing_atom(row.emotion)

      values = %{
        :"#{emotion}_count" => row.count,
        :"#{emotion}_stats_revision" => row.revision,
        :"latest_#{emotion}_users" => row.members,
        :"#{emotion}_preview_revision" => row.preview_revision,
        :"#{emotion}_preview_pending" => row.preview_pending,
        :"viewer_has_#{emotion}ed" => row.viewer_has_reacted,
        :"published_viewer_has_#{emotion}ed" => row.published_viewer_has_reacted,
        revision_total: row.revision,
        stats_pending_repair: row.stats_pending_repair
      }

      Map.update(states, row.target_id, values, fn previous ->
        Map.merge(previous, values, fn
          :stats_pending_repair, a, b -> a or b
          :revision_total, a, b -> a + b
          _, _, b -> b
        end)
      end)
    end)
  end

  defp empty_state(%{collection?: true}) do
    DefaultViewerState.article()
    |> Map.delete(:emotions)
  end

  defp empty_state(_info) do
    DefaultViewerState.comment()
    |> Map.delete(:emotions)
  end

  defp value(data, key, default) when is_map(data), do: Map.get(data, key, default) || default
  defp value(_data, _key, default), do: default
end
