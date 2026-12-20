defmodule GroupherServer.CMS.Interactions.Projection.Query do
  @moduledoc """
  Reads batched, derived Interaction state without loading reaction fact rows.

  Anonymous reads deliberately compile no bitmap membership expressions.

      Projection -> Query -> DefaultViewerState + projection rows
  """

  require GroupherServer.CMS.Model.Interaction.RoaringBitmap
  require GroupherServer.CMS.Interactions.ErrorCat

  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Repo}

  alias Accounts.Model.User
  alias CMS.{Artiment.Matcher, EmotionFormatter, Model.Interaction.RoaringBitmap}
  alias CMS.Interactions.{Config, DefaultViewerState, ErrorCat, Reactions, Projection}

  alias CMS.Model.Embeds
  alias CMS.Interactions.Model.MemberPreviewBatch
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
         state when is_map(state) <- viewer_state(target, viewer) do
      member_list(state, type, emotion)
    end
  end

  defp member_list(state, :upvote, nil) do
    {:ok,
     %{
       latest_users: state.latest_upvoted_users,
       preview_revision: state.upvote_preview_revision,
       preview_pending: state.upvote_preview_pending
     }}
  end

  defp member_list(%{collects_count: _} = state, :collect, nil) do
    {:ok,
     %{
       latest_users: state.latest_collected_users,
       preview_revision: state.collect_preview_revision,
       preview_pending: state.collect_preview_pending
     }}
  end

  defp member_list(state, :emotion, emotion) do
    case Enum.find(state.emotions, &(&1.emotion == emotion)) do
      nil -> {:error, ErrorCat.unknown_emotion()}
      entry -> {:ok, Map.take(entry, [:latest_users, :preview_revision, :preview_pending])}
    end
  end

  defp member_list(_state, _type, _emotion), do: {:error, ErrorCat.unsupported_artiment()}

  @doc "Returns public presentation state without viewer bitmap membership checks."
  @spec public_state(struct(), keyword()) :: map() | {:error, term()}
  def public_state(artiment, opts \\ []), do: viewer_state(artiment, nil, opts)

  @doc "Returns batched public presentation state without viewer bitmap membership checks."
  @spec public_states([struct()], keyword()) :: map() | {:error, term()}
  def public_states(artiments, opts \\ []), do: viewer_states(artiments, nil, opts)

  @doc "批量读取文章列表的点赞头像、版本和待刷新状态。"
  def article_upvote_previews(:post, ids) when is_list(ids) do
    rows = AsyncRead.states(ids, nil)

    {:ok,
     Map.new(ids, fn id ->
       {id,
        Map.take(
          Map.get(rows, id, %{
            latest_upvoted_users: [],
            upvote_preview_revision: 0,
            upvote_preview_pending: false
          }),
          [
            :latest_upvoted_users,
            :upvote_preview_revision,
            :upvote_preview_pending
          ]
        )}
     end)}
  end

  def article_upvote_previews(thread, ids) when thread in @article_threads and is_list(ids) do
    with {:ok, info} <- Matcher.match_interaction(thread) do
      rows =
        info
        |> fixed_preview_query(ids)
        |> Repo.all()
        |> Map.new(&{&1.target_id, &1})

      {:ok,
       Map.new(ids, fn id ->
         row = Map.get(rows, id, %{})

         {id,
          %{
            latest_upvoted_users:
              Enum.map(value(row, :latest_upvoted_users, []), &Embeds.User.normalize/1),
            upvote_preview_revision: value(row, :upvote_preview_revision, 0),
            upvote_preview_pending: value(row, :upvote_preview_pending, false)
          }}
       end)}
    end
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
      interaction_revision: value(state, :interaction_revision, 0),
      latest_upvoted_users:
        Enum.map(value(state, :latest_upvoted_users, []), &Embeds.User.normalize/1),
      upvote_preview_revision: value(state, :upvote_preview_revision, 0),
      upvote_preview_pending: value(state, :upvote_preview_pending, false),
      emotions: emotions(state, :comment),
      viewer_has_upvoted: value(state, :viewer_has_upvoted, false)
    })
  end

  defp build(state, type, _opts) when type in @article_threads do
    DefaultViewerState.article()
    |> Map.merge(%{
      upvotes_count: value(state, :upvotes_count, 0),
      interaction_revision: value(state, :interaction_revision, 0),
      collects_count: value(state, :collects_count, 0),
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
        latest_users:
          Enum.map(value(values, :"latest_#{emotion}_users", []), &Embeds.User.normalize/1),
        preview_revision: value(values, :"#{emotion}_preview_revision", 0),
        preview_pending: value(values, :"#{emotion}_preview_pending", false),
        viewer_has_reacted: value(values, :"viewer_has_#{emotion}ed", false)
      })
    end)
  end

  defp fixed_counts_for(%{artiment: :post} = info, target_ids) do
    collection =
      Repo.all(
        from(r in info.reaction_info_model,
          where: r.article_id in ^target_ids,
          select: {r.article_id, r.collects_count}
        )
      )
      |> Map.new()

    AsyncRead.counts(target_ids)
    |> Map.new(fn {id, row} ->
      {id, Map.put(row, :collects_count, Map.get(collection, id, 0))}
    end)
  end

  defp fixed_counts_for(info, target_ids) do
    target_ids = Enum.uniq(target_ids)

    if target_ids == [] do
      %{}
    else
      query =
        from(info_row in info.reaction_info_model,
          where: field(info_row, ^info.foreign_key) in ^target_ids,
          select: %{
            target_id: field(info_row, ^info.foreign_key),
            upvotes_count: info_row.upvotes_count,
            interaction_revision: info_row.interaction_revision
          }
        )

      query =
        if Map.get(info, :collection?, false) do
          select_merge(query, [info_row], %{collects_count: info_row.collects_count})
        else
          query
        end

      query
      |> Repo.all()
      |> Map.new(fn row -> {row.target_id, row} end)
    end
  end

  defp fixed_stats_by_target(%{artiment: :post} = info, target_ids, user) do
    user_id = if match?(%User{}, user), do: user.id

    collection =
      from(r in info.reaction_info_model,
        as: :fixed_info,
        where: r.article_id in ^target_ids,
        select: %{target_id: r.article_id}
      )
      |> maybe_select_collection_stats(info, user_id)
      |> Repo.all()
      |> Map.new(&{&1.target_id, &1})

    AsyncRead.states(target_ids, user)
    |> Map.new(fn {id, row} -> {id, Map.merge(Map.get(collection, id, %{}), row)} end)
  end

  defp fixed_stats_by_target(info, target_ids, user) do
    user_id = if match?(%User{}, user), do: user.id

    info
    |> fixed_preview_query(target_ids)
    |> select_merge([fixed_info: row], %{
      upvotes_count: row.upvotes_count,
      interaction_revision: row.interaction_revision
    })
    |> select_fixed_viewer_state(user_id)
    |> maybe_select_collection_stats(info, user_id)
    |> Repo.all()
    |> Map.new(fn fixed -> {fixed.target_id, Map.merge(empty_state(info), fixed)} end)
  end

  defp fixed_preview_query(info, target_ids) do
    target_id_field = info.foreign_key

    from(info_row in info.reaction_info_model,
      as: :fixed_info,
      left_join: batch in MemberPreviewBatch,
      on:
        field(batch, ^target_id_field) == field(info_row, ^target_id_field) and
          batch.type == :upvote and is_nil(batch.emotion),
      where: field(info_row, ^target_id_field) in ^target_ids,
      select: %{
        target_id: field(info_row, ^target_id_field),
        latest_upvoted_users: info_row.latest_upvoted_users,
        upvote_preview_revision: info_row.upvote_preview_revision,
        upvote_preview_pending: not is_nil(batch.batch_id)
      }
    )
  end

  defp emotion_stats_by_target(
         %{emotion_info_model: schema, foreign_key: target_id_field},
         target_ids,
         user,
         emotion_type
       ) do
    user_id = if match?(%User{}, user), do: user.id

    from(info in schema,
      left_join: batch in MemberPreviewBatch,
      on:
        field(batch, ^target_id_field) == field(info, ^target_id_field) and batch.type == :emotion and
          batch.emotion == info.emotion,
      where: field(info, ^target_id_field) in ^target_ids,
      select: %{
        target_id: field(info, ^target_id_field),
        emotion: info.emotion,
        latest_users: info.latest_users,
        preview_revision: info.preview_revision,
        preview_pending: not is_nil(batch.batch_id),
        count: info.users_count
      }
    )
    |> select_emotion_viewer_state(user_id)
    |> Repo.all()
    |> Enum.group_by(& &1.target_id)
    |> Map.new(fn {target_id, rows} ->
      emotions = Enum.reduce(rows, %{}, &Map.merge(&2, emotion_embed(&1, emotion_type)))
      {target_id, emotions}
    end)
  end

  defp emotion_embed(row, emotion_type) do
    case Reactions.Emotion.decode(row.emotion, emotion_type) do
      {:ok, emotion} ->
        %{
          :"#{emotion}_count" => row.count,
          :"latest_#{emotion}_users" => row.latest_users,
          :"#{emotion}_preview_revision" => row.preview_revision,
          :"#{emotion}_preview_pending" => row.preview_pending,
          :"viewer_has_#{emotion}ed" => Map.get(row, :viewer_has_reacted, false)
        }

      {:error, ErrorCat.error_pattern(reason: :unknown_emotion)} ->
        :telemetry.execute([:groupher, :cms, :interactions, :unknown_emotion], %{count: 1}, %{
          emotion: row.emotion,
          type: emotion_type
        })

        %{}
    end
  end

  defp empty_state(%{collection?: true}) do
    DefaultViewerState.article()
    |> Map.delete(:emotions)
  end

  defp empty_state(_info) do
    DefaultViewerState.comment()
    |> Map.delete(:emotions)
  end

  defp select_fixed_viewer_state(query, nil) do
    select_merge(query, %{
      viewer_has_upvoted: false
    })
  end

  defp select_fixed_viewer_state(query, user_id) do
    select_merge(query, [info], %{
      viewer_has_upvoted: RoaringBitmap.contains(info.upvoted_user_ids, ^user_id)
    })
  end

  defp select_emotion_viewer_state(query, nil) do
    select_merge(query, %{viewer_has_reacted: false})
  end

  defp select_emotion_viewer_state(query, user_id) do
    select_merge(query, [info], %{
      viewer_has_reacted: RoaringBitmap.contains(info.user_ids, ^user_id)
    })
  end

  defp maybe_select_collection_stats(query, %{collection?: true, foreign_key: key}, user_id) do
    query =
      from([info] in query,
        left_join: batch in MemberPreviewBatch,
        on:
          field(batch, ^key) == field(info, ^key) and batch.type == :collect and
            is_nil(batch.emotion),
        select_merge: %{
          collects_count: info.collects_count,
          latest_collected_users: info.latest_collected_users,
          collect_preview_revision: info.collect_preview_revision,
          collect_preview_pending: not is_nil(batch.batch_id)
        }
      )

    if is_nil(user_id) do
      select_merge(query, %{viewer_has_collected: false})
    else
      select_merge(query, [info], %{
        viewer_has_collected: RoaringBitmap.contains(info.collected_user_ids, ^user_id)
      })
    end
  end

  defp maybe_select_collection_stats(query, _info, _user_id), do: query

  defp value(data, key, default) when is_map(data), do: Map.get(data, key, default) || default
  defp value(_data, _key, default), do: default
end
