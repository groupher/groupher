defmodule GroupherServer.CMS.Interactions.Projection.Sync do
  @moduledoc """
  Synchronizes derived Interaction state after an authoritative fact changes.

  Reaction callers invoke these functions inside their existing transaction.
  Reactions -> Sync -> reaction and emotion info rows
  """

  require GroupherServer.CMS.Model.Interaction.RoaringBitmap

  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Repo}

  alias Accounts.Model.User
  alias CMS.Artiment.Matcher
  alias CMS.Interactions.{ErrorCat, MemberPreviews}

  alias CMS.Model.{
    BlogReactionInfo,
    ChangelogReactionInfo,
    Comment,
    CommentReactionInfo,
    DocReactionInfo,
    PostReactionInfo
  }

  alias CMS.Model.Interaction.RoaringBitmap

  @upvote_snapshot_fields [:id, :upvotes_count, :interaction_revision, :interaction_snapshot_at]

  @interaction_revision_schemas [
    BlogReactionInfo,
    ChangelogReactionInfo,
    CommentReactionInfo,
    DocReactionInfo,
    PostReactionInfo
  ]

  defmodule ProjectionSpec do
    @moduledoc """
    Describes the storage fields updated for one interaction projection.

        interaction kind
          -> ProjectionSpec
          -> projection row update
    """
    @enforce_keys [:schema]
    defstruct [:bitmap_field, :count_field | @enforce_keys]
  end

  defmodule ProjectionChange do
    @moduledoc """
    Describes the actor and operation applied to an interaction projection.

        actor operation
          -> ProjectionChange
          -> projection row update
    """
    @enforce_keys [:user_id, :operation, :increment_revision?]
    defstruct @enforce_keys
  end

  @doc """
  Applies an already-created upvote fact.

  ## Examples

      Projection.Sync.add_upvote(article, actor)

  """
  @spec add_upvote(struct(), User.t()) :: {:ok, map()} | {:error, term()}
  def add_upvote(%Comment{} = comment, actor) do
    sync_comment_fixed(comment, :upvote, actor, :add)
  end

  def add_upvote(article, actor), do: sync_article_fixed(article, :upvote, actor, :add)

  @doc """
  Removes an already-deleted upvote fact.

  ## Examples

      Projection.Sync.remove_upvote(article, actor)

  """
  @spec remove_upvote(struct(), User.t()) :: {:ok, map()} | {:error, term()}
  def remove_upvote(%Comment{} = comment, actor) do
    sync_comment_fixed(comment, :upvote, actor, :remove)
  end

  def remove_upvote(article, actor), do: sync_article_fixed(article, :upvote, actor, :remove)

  @doc """
  Applies an already-created Article collect fact.

  ## Examples

      Projection.Sync.add_collect(article, actor)

  """
  @spec add_collect(struct(), User.t()) :: {:ok, map()} | {:error, term()}
  def add_collect(article, actor), do: sync_article_fixed(article, :collect, actor, :add)

  @doc """
  Removes an already-deleted Article collect fact.

  ## Examples

      Projection.Sync.remove_collect(article, actor)

  """
  @spec remove_collect(struct(), User.t()) :: {:ok, map()} | {:error, term()}
  def remove_collect(article, actor), do: sync_article_fixed(article, :collect, actor, :remove)

  @doc """
  Applies an already-created emotion fact.

  ## Examples

      Projection.Sync.add_emotion(article, :heart, actor)

  """
  @spec add_emotion(struct(), atom(), User.t()) :: {:ok, map()} | {:error, term()}
  def add_emotion(%Comment{} = comment, emotion, actor) do
    sync_comment_emotion(comment, emotion, actor, :add)
  end

  def add_emotion(article, emotion, actor) do
    sync_article_emotion(article, emotion, actor, :add)
  end

  @doc """
  Removes an already-deleted emotion fact.

  ## Examples

      Projection.Sync.remove_emotion(article, :heart, actor)

  """
  @spec remove_emotion(struct(), atom(), User.t()) :: {:ok, map()} | {:error, term()}
  def remove_emotion(%Comment{} = comment, emotion, actor) do
    sync_comment_emotion(comment, emotion, actor, :remove)
  end

  def remove_emotion(article, emotion, actor) do
    sync_article_emotion(article, emotion, actor, :remove)
  end

  @doc """
  Applies an already-created report fact.

  ## Examples

      Projection.Sync.add_report(article, actor)

  """
  @spec add_report(struct(), User.t()) :: {:ok, map()} | {:error, term()}
  def add_report(%Comment{} = comment, actor) do
    sync_comment_fixed(comment, :report, actor, :add)
  end

  def add_report(article, actor), do: sync_article_fixed(article, :report, actor, :add)

  @doc """
  Removes an already-deleted report fact.

  ## Examples

      Projection.Sync.remove_report(article, actor)

  """
  @spec remove_report(struct(), User.t()) :: {:ok, map()} | {:error, term()}
  def remove_report(%Comment{} = comment, actor) do
    sync_comment_fixed(comment, :report, actor, :remove)
  end

  def remove_report(article, actor), do: sync_article_fixed(article, :report, actor, :remove)

  defp sync_article_fixed(article, reaction, %User{} = user, operation)
       when reaction in [:collect, :report, :upvote] and operation in [:add, :remove] do
    with {:ok, info} <- Matcher.match_interaction(article) do
      sync_fixed(info, article.id, reaction, user, operation)
    end
  end

  defp sync_comment_fixed(comment, reaction, %User{} = user, operation)
       when reaction in [:report, :upvote] and operation in [:add, :remove] do
    sync_fixed(interaction_info(:comment), comment.id, reaction, user, operation)
  end

  defp sync_article_emotion(article, emotion, %User{} = user, operation)
       when is_atom(emotion) and operation in [:add, :remove] do
    with {:ok, info} <- Matcher.match_interaction(article) do
      sync_emotion(info, article.id, emotion, user, operation)
    end
  end

  defp sync_comment_emotion(comment, emotion, %User{} = user, operation)
       when is_atom(emotion) and operation in [:add, :remove] do
    sync_emotion(interaction_info(:comment), comment.id, emotion, user, operation)
  end

  defp sync_fixed(
         %{reaction_info_model: PostReactionInfo} = info,
         article_id,
         :upvote,
         user,
         :add
       ) do
    with {:ok, updated} <- add_post_upvote(article_id, user.id),
         {:ok, _} <- MemberPreviews.request(info, article_id, :upvote) do
      {:ok, updated}
    end
  end

  defp sync_fixed(info, target_id, reaction, user, operation) do
    reaction_info = lock_reaction_info(info, target_id)

    with {:ok, updated} <-
           update_projection!(
             reaction_info.id,
             %ProjectionSpec{
               schema: info.reaction_info_model,
               bitmap_field: bitmap_field(reaction),
               count_field: count_field(reaction)
             },
             %ProjectionChange{
               user_id: user.id,
               operation: operation,
               increment_revision?: reaction in [:upvote, :collect]
             }
           ),
         {:ok, _} <- MemberPreviews.request(info, target_id, reaction) do
      {:ok, updated}
    end
  end

  @doc "Updates the Post counter for a producer that durably schedules its own preview."
  def add_post_upvote(article_id, user_id) do
    input = [%{article_id: article_id, user_id: user_id}]
    now = DateTime.utc_now(:second)

    first_vote =
      from(v in values(input, %{article_id: Ecto.UUID, user_id: :integer}),
        select: %{
          article_id: v.article_id,
          upvoted_user_ids: RoaringBitmap.add(nil, v.user_id),
          upvotes_count: 1,
          interaction_revision: 1,
          inserted_at: type(^now, :utc_datetime),
          updated_at: type(^now, :utc_datetime)
        }
      )

    next_vote =
      from(r in PostReactionInfo,
        update: [
          inc: [upvotes_count: 1, interaction_revision: 1],
          set: [
            upvoted_user_ids: RoaringBitmap.add(r.upvoted_user_ids, ^user_id),
            interaction_snapshot_at: fragment("date_trunc('second', clock_timestamp())"),
            updated_at: fragment("date_trunc('second', clock_timestamp())")
          ]
        ]
      )

    case Repo.insert_all(PostReactionInfo, first_vote,
           on_conflict: next_vote,
           conflict_target: projection_conflict_target(:article_id),
           returning: @upvote_snapshot_fields
         ) do
      {1, [%{interaction_snapshot_at: nil, id: id}]} ->
        # 首建也可能等待另一个建行事务回滚。得到唯一键后再取时间，避免跨小时记早。
        stamp_first_post_vote(id)

      {1, [updated]} ->
        {:ok, Map.take(updated, @upvote_snapshot_fields)}

      {0, _} ->
        {:error, ErrorCat.projection_not_updated()}
    end
  end

  @doc "Removes the committed vote from the Post bitmap and returns the new total and revision."
  def remove_post_upvote(article_id, user_id) do
    query =
      from(r in PostReactionInfo,
        where: r.article_id == ^article_id and r.upvotes_count > 0,
        update: [
          inc: [upvotes_count: -1, interaction_revision: 1],
          set: [
            upvoted_user_ids: RoaringBitmap.remove(r.upvoted_user_ids, ^user_id),
            interaction_snapshot_at: fragment("date_trunc('second', clock_timestamp())"),
            updated_at: fragment("date_trunc('second', clock_timestamp())")
          ]
        ],
        select: map(r, ^@upvote_snapshot_fields)
      )

    case Repo.update_all(query, []) do
      {1, [updated]} -> {:ok, updated}
      {0, _} -> {:error, ErrorCat.projection_not_updated()}
    end
  end

  defp stamp_first_post_vote(id) do
    query =
      from(r in PostReactionInfo,
        where: r.id == ^id,
        update: [
          set: [interaction_snapshot_at: fragment("date_trunc('second', clock_timestamp())")]
        ],
        select: map(r, ^@upvote_snapshot_fields)
      )

    case Repo.update_all(query, []) do
      {1, [updated]} -> {:ok, updated}
      {0, _} -> {:error, ErrorCat.projection_not_updated()}
    end
  end

  defp sync_emotion(info, target_id, emotion, user, operation) do
    emotion_info = lock_emotion_info(info, target_id, emotion)

    with {:ok, updated} <-
           update_projection!(
             emotion_info.id,
             %ProjectionSpec{
               schema: info.emotion_info_model,
               bitmap_field: :user_ids,
               count_field: :users_count
             },
             %ProjectionChange{user_id: user.id, operation: operation, increment_revision?: false}
           ),
         {:ok, revision} <- bump_interaction_revision(info, target_id),
         {:ok, _} <- MemberPreviews.request(info, target_id, {:emotion, emotion}) do
      {:ok, Map.merge(updated, revision)}
    end
  end

  @doc "Repairs owner counters from the current bitmaps under the online writers' lock order."
  def rebuild_counts(%CMS.Model.Article{} = article) do
    with {:ok, info} <- Matcher.match_interaction(article) do
      Repo.transact(fn ->
        with id when not is_nil(id) <-
               Repo.one(
                 from(a in CMS.Model.Article,
                   where: a.id == ^article.id,
                   select: a.id,
                   lock: "FOR KEY SHARE"
                 )
               ) do
          # Lock only existing emotion rows. A concurrent first write creates
          # its own correctly initialized row and advances the shared revision.
          rows =
            Repo.all(
              from(e in info.emotion_info_model,
                where: e.article_id == ^id,
                order_by: e.emotion,
                select: e.id,
                lock: "FOR UPDATE"
              )
            )

          Repo.update_all(
            from(e in info.emotion_info_model,
              where: e.id in ^rows,
              update: [set: [users_count: RoaringBitmap.cardinality(e.user_ids)]]
            ),
            []
          )

          fixed = lock_reaction_info(info, id)

          Repo.update_all(
            from(r in info.reaction_info_model,
              where: r.id == ^fixed.id,
              update: [
                inc: [interaction_revision: 1],
                set: [
                  upvotes_count: RoaringBitmap.cardinality(r.upvoted_user_ids),
                  collects_count: RoaringBitmap.cardinality(r.collected_user_ids),
                  interaction_snapshot_at: fragment("date_trunc('second', clock_timestamp())"),
                  updated_at: ^DateTime.utc_now(:second)
                ]
              ]
            ),
            []
          )

          {:ok, :pass}
        else
          nil -> {:error, :article_not_found}
        end
      end)
    end
  end

  defp bump_interaction_revision(
         %{reaction_info_model: schema, foreign_key: target_id_field},
         target_id
       ) do
    insert_info(schema, target_id_field, target_id)

    fields =
      if schema == CommentReactionInfo do
        [:interaction_revision]
      else
        [:interaction_revision, :interaction_snapshot_at]
      end

    query =
      from(info in schema,
        where: field(info, ^target_id_field) == ^target_id,
        select: map(info, ^fields)
      )

    case Repo.update_all(query,
           inc: [interaction_revision: 1],
           set: revision_fields(schema, updated_at: DateTime.utc_now(:second))
         ) do
      {1, [revision]} -> {:ok, revision}
      {0, _} -> {:error, ErrorCat.projection_not_updated()}
    end
  end

  defp lock_reaction_info(
         %{reaction_info_model: schema, foreign_key: target_id_field},
         target_id
       ) do
    insert_info(schema, target_id_field, target_id)

    from(info in schema,
      where: field(info, ^target_id_field) == ^target_id,
      lock: "FOR UPDATE",
      select: %{id: info.id}
    )
    |> Repo.one!()
  end

  defp lock_emotion_info(
         %{emotion_info_model: schema, foreign_key: target_id_field},
         target_id,
         emotion
       ) do
    insert_emotion_info(schema, target_id_field, target_id, emotion)

    from(info in schema,
      where: field(info, ^target_id_field) == ^target_id and info.emotion == ^to_string(emotion),
      lock: "FOR UPDATE",
      select: %{id: info.id}
    )
    |> Repo.one!()
  end

  defp insert_info(schema, target_id_field, target_id) do
    now = DateTime.utc_now(:second)

    Repo.insert_all(
      schema,
      [%{target_id_field => target_id, inserted_at: now, updated_at: now}],
      on_conflict: :nothing,
      conflict_target: projection_conflict_target(target_id_field)
    )
  end

  defp insert_emotion_info(schema, target_id_field, target_id, emotion) do
    now = DateTime.utc_now(:second)

    Repo.insert_all(
      schema,
      [
        %{
          target_id_field => target_id,
          emotion: to_string(emotion),
          inserted_at: now,
          updated_at: now
        }
      ],
      on_conflict: :nothing,
      conflict_target: emotion_projection_conflict_target(target_id_field)
    )
  end

  defp update_projection!(
         info_id,
         %ProjectionSpec{} = spec,
         %ProjectionChange{} = change
       ) do
    set = [{:updated_at, DateTime.utc_now(:second)}]
    set = maybe_put_bitmap(set, spec.bitmap_field, change)
    updates = [set: set]

    updates =
      case spec.count_field do
        nil ->
          updates

        field ->
          delta = if change.operation == :add, do: 1, else: -1
          Keyword.put(updates, :inc, [{field, delta}])
      end

    updates =
      if change.increment_revision? do
        maybe_increment_revision(updates, spec.schema)
      else
        updates
      end

    query = from(info in spec.schema, where: info.id == ^info_id)

    query =
      if change.operation == :remove and not is_nil(spec.count_field) do
        where(query, [info], field(info, ^spec.count_field) > 0)
      else
        query
      end

    query =
      cond do
        spec.count_field == :users_count ->
          select(query, [info], map(info, [:id, :users_count]))

        spec.count_field == :upvotes_count and spec.schema != CommentReactionInfo ->
          select(
            query,
            [info],
            map(info, ^@upvote_snapshot_fields)
          )

        true ->
          query
      end

    case Repo.update_all(query, updates) do
      {1, [updated]} -> {:ok, updated}
      {1, nil} -> {:ok, %{id: info_id}}
      {0, _} -> {:error, ErrorCat.projection_not_updated()}
    end
  end

  defp maybe_increment_revision(updates, schema) do
    if schema in @interaction_revision_schemas do
      updates
      |> Keyword.update!(:set, &revision_fields(schema, &1))
      |> Keyword.update(:inc, [], fn existing ->
        [{:interaction_revision, 1} | existing]
      end)
    else
      updates
    end
  end

  defp revision_fields(CommentReactionInfo, fields), do: fields

  defp revision_fields(_article_schema, fields) do
    [
      {:interaction_snapshot_at, dynamic([], fragment("date_trunc('second', clock_timestamp())"))}
      | fields
    ]
  end

  defp bitmap_field(:collect), do: :collected_user_ids
  defp bitmap_field(:report), do: nil
  defp bitmap_field(:upvote), do: :upvoted_user_ids

  defp count_field(:upvote), do: :upvotes_count
  defp count_field(:collect), do: :collects_count
  defp count_field(:report), do: :reports_count
  defp maybe_put_bitmap(attrs, nil, _change), do: attrs

  defp maybe_put_bitmap(attrs, field, %ProjectionChange{operation: :add, user_id: user_id}) do
    bitmap = dynamic([info], RoaringBitmap.add(field(info, ^field), ^user_id))
    [{field, bitmap} | attrs]
  end

  defp maybe_put_bitmap(attrs, field, %ProjectionChange{operation: :remove, user_id: user_id}) do
    bitmap = dynamic([info], RoaringBitmap.remove(field(info, ^field), ^user_id))
    [{field, bitmap} | attrs]
  end

  defp interaction_info(artiment) do
    {:ok, info} = Matcher.match_interaction(artiment)
    info
  end

  defp projection_conflict_target(:article_id) do
    {:unsafe_fragment, "(article_id) WHERE article_id IS NOT NULL"}
  end

  defp projection_conflict_target(target_id_field), do: [target_id_field]

  defp emotion_projection_conflict_target(:article_id) do
    {:unsafe_fragment, "(article_id, emotion) WHERE article_id IS NOT NULL"}
  end

  defp emotion_projection_conflict_target(target_id_field), do: [target_id_field, :emotion]
end
