defmodule GroupherServer.CMS.Comments.Summary do
  @moduledoc """
  Maintains Comment-owned summaries around one canonical fact change.

      caller transaction + ArticleStats row lock
        -> before contribution -> fact mutation -> after contribution
        -> atomic Article/root counters, bounded members and owner revisions

  Nested changes to the same Comment are coalesced at the outer boundary. Reads
  never call this module and it does not initialize or repair missing summaries.
  """
  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Repo}
  alias Accounts.Model.User

  alias CMS.Model.{
    Article,
    ArticleStats,
    Comment,
    CommentBody,
    CommentLifecycle,
    CommentReviewBlock
  }

  alias CMS.Snapshot.Members

  @active_key {__MODULE__, :active_comments}

  @doc "Applies a fact mutation and its summary delta in the caller's transaction."
  @spec with_change(Comment.t(), Ecto.UUID.t(), (-> {:ok, term()} | {:error, term()})) ::
          {:ok, term()} | {:error, term()}
  def with_change(%Comment{} = comment, operation_ref, fun)
      when is_binary(operation_ref) and is_function(fun, 0) do
    track_change(comment, operation_ref, fun, %{})
  end

  @doc "Tracks a freshly inserted Comment before its command initializes the Lifecycle."
  def with_creation(
        %Article{id: article_id} = article,
        %Comment{article_id: article_id, body: %CommentBody{}} = comment,
        operation_ref,
        fun
      ) do
    track_change(comment, operation_ref, fun, %{article: article})
  end

  @doc "Updates the current Post summary and returns the effects to record in the creation intent."
  def with_post_creation(
        %Article{id: article_id, thread: :post} = article,
        %Comment{article_id: article_id, root_comment_id: nil, body: %CommentBody{}} = comment,
        %User{id: author_id} = author,
        operation_ref,
        fun
      )
      when author_id == comment.author_id do
    track_change(comment, operation_ref, fun, %{article: article, post_author: author})
  end

  defp track_change(comment, operation_ref, fun, opts) do
    active = Process.get(@active_key, MapSet.new())

    cond do
      not Repo.in_transaction?() ->
        {:error, :comment_summary_requires_transaction}

      MapSet.member?(active, comment.id) ->
        fun.()

      true ->
        Process.put(@active_key, MapSet.put(active, comment.id))

        try do
          creating_article = opts[:article]

          with %Article{} = article <- creating_article || Repo.get(Article, comment.article_id),
               %ArticleStats{} = stats <- lock_stats(article),
               {:ok, before} <- before_change(creating_article, comment),
               {:ok, value} <- fun.(),
               {:ok, current} <- after_change(comment, before, value, opts),
               {:ok, change} <-
                 persist_change(article, stats, before, current, opts[:post_author]) do
            complete_change(article, before, current, change, operation_ref, value, opts)
          else
            nil -> {:error, :comment_summary_owner_missing}
            {:error, _reason} = error -> error
          end
        after
          if MapSet.size(active) == 0 do
            Process.delete(@active_key)
          else
            Process.put(@active_key, active)
          end
        end
    end
  end

  @doc "Tracks Comment Lifecycle/restriction changes and leaves other resource owners alone."
  @spec for_lifecycle(struct(), Ecto.UUID.t(), (-> {:ok, term()} | {:error, term()})) ::
          {:ok, term()} | {:error, term()}
  def for_lifecycle(%CommentLifecycle{comment_id: id}, operation_ref, fun) do
    if Repo.in_transaction?() and not MapSet.member?(Process.get(@active_key, MapSet.new()), id) do
      case Repo.get(Comment, id) do
        %Comment{} = comment -> with_change(comment, operation_ref, fun)
        nil -> {:error, :comment_summary_target_missing}
      end
    else
      fun.()
    end
  end

  def for_lifecycle(_lifecycle, _operation_ref, fun), do: fun.()

  defp lock_stats(article) do
    ArticleStats
    |> where([s], s.article_id == ^article.id and s.thread == ^article.thread)
    |> lock("FOR UPDATE")
    |> Repo.one()
  end

  defp before_change(nil, comment), do: contribution(comment.id)

  defp before_change(%Article{}, %Comment{body: body} = comment) do
    {:ok,
     %{
       comment: comment,
       body_version: body.version,
       state: nil,
       blocked_scopes: nil,
       visible?: false,
       entry?: false
     }}
  end

  # The top-level Post creation only stores review requests. Its system and
  # Community reviews cannot add an initial restriction to the shared Comment.
  defp after_change(_comment, before, %{comment_lifecycle: %CommentLifecycle{state: :visible}}, %{
         post_author: %User{}
       }) do
    {:ok, %{before | state: :visible, visible?: true, entry?: true}}
  end

  defp after_change(comment, _before, _value, _opts), do: contribution(comment.id)

  defp contribution(id) do
    scopes =
      from(block in CommentReviewBlock,
        where: block.comment_id == parent_as(:summary_comment).id and is_nil(block.resolved_at),
        select:
          fragment("array_agg(DISTINCT ? ORDER BY ?)", block.community_id, block.community_id)
      )

    query =
      from(c in Comment,
        as: :summary_comment,
        left_join: lifecycle in CommentLifecycle,
        on: lifecycle.comment_id == c.id,
        left_join: body in CommentBody,
        on: body.comment_id == c.id,
        where: c.id == ^id,
        select: %{
          comment: c,
          state: lifecycle.state,
          body_version: body.version,
          blocked_scopes: subquery(scopes)
        }
      )

    case Repo.one(query) do
      nil ->
        {:error, :comment_summary_target_missing}

      row ->
        unblocked? = is_nil(row.blocked_scopes)

        {:ok,
         row
         |> Map.put(:visible?, row.state == :visible and unblocked?)
         |> Map.put(:entry?, row.state in [:visible, :deleted] and unblocked?)}
    end
  end

  defp active_blocks do
    from(block in CommentReviewBlock,
      where: block.comment_id == parent_as(:summary_comment).id and is_nil(block.resolved_at),
      select: 1
    )
  end

  defp effective_comments do
    blocks = active_blocks()

    from(c in Comment,
      as: :summary_comment,
      join: lifecycle in CommentLifecycle,
      on: lifecycle.comment_id == c.id,
      where: lifecycle.state == :visible and not exists(subquery(blocks))
    )
  end

  defp persist_change(article, stats, before, current, author) do
    if public_change?(before, current) do
      delta = contribution_delta(before.visible?, current.visible?)

      with {:ok, participants} <-
             article_members(stats, article, before, current, author),
           {:ok, participant_delta} <-
             update_article(stats, current.comment, delta, author, participants),
           {:ok, :pass} <- update_root(article.id, before, current) do
        {:ok,
         %{
           revision: stats.comments_revision + 1,
           count_changed?: delta != 0,
           participant_delta: participant_delta
         }}
      end
    else
      {:ok, %{revision: nil, count_changed?: false, participant_delta: 0}}
    end
  end

  defp participant_in_preview?(stats, %User{id: author_id}) do
    # The row is locked and its preview predates this new Comment. A present
    # user already has a visible Comment.
    Enum.any?(stats.comments_participants || [], &(&1.id == author_id))
  end

  defp participant_in_preview?(_stats, nil), do: false

  defp article_members(stats, _article, _before, %{visible?: true}, %User{login: login} = author)
       when is_binary(login) and login != "" do
    Members.promote(stats.comments_participants, author, 10)
  end

  defp article_members(stats, article, before, current, _author) do
    next_members(stats.comments_participants, article.id, nil, before, current, 10)
  end

  defp complete_change(_article, _before, _current, change, _operation_ref, value, %{
         post_author: %User{}
       }) do
    summary = %{
      revision: change.revision,
      count_changed?: change.count_changed?,
      ticket_changed?: change.participant_delta != 0
    }

    {:ok, {value, summary}}
  end

  defp complete_change(article, before, current, change, operation_ref, value, _opts) do
    with {:ok, :pass} <- summary_changed(article, change, operation_ref),
         {:ok, :pass} <-
           update_ticket_sources(
             article,
             before,
             current,
             change.participant_delta,
             operation_ref
           ) do
      {:ok, value}
    end
  end

  defp summary_changed(_article, %{revision: nil}, _operation_ref), do: {:ok, :pass}

  defp summary_changed(article, change, operation_ref) do
    CMS.Comments.Effects.summary_changed(
      article,
      change.revision,
      change.count_changed?,
      operation_ref,
      false
    )
  end

  defp update_ticket_sources(article, before, current, participant_delta, operation_ref) do
    if source_visibility(article.thread, before) != source_visibility(article.thread, current) do
      # 普通文章里同一作者还有公开评论时，文章成员资格未变；Doc 还须按社区重查。
      with {:ok, :pass} <-
             CMS.Tickets.InteractionIntents.comment_visibility_changed(
               current.comment,
               before.state,
               operation_ref
             ) do
        if article.thread == :doc or participant_delta != 0 do
          CMS.Tickets.InteractionIntents.source_changed(
            article,
            current.comment.author_id,
            operation_ref
          )
        else
          {:ok, :pass}
        end
      end
    else
      {:ok, :pass}
    end
  end

  # 与公开评论 Gate 一致。平台限制对所有绑定生效，Doc 还须考虑单社区限制。
  defp source_visibility(_thread, %{state: state}) when state != :visible, do: :hidden
  defp source_visibility(_thread, %{blocked_scopes: nil}), do: :visible

  defp source_visibility(thread, %{blocked_scopes: scopes}) do
    cond do
      nil in scopes -> :hidden
      thread == :doc -> {:hidden_in, scopes}
      true -> :visible
    end
  end

  defp public_change?(before, current) do
    {before.visible?, before.entry?, before.state, before.body_version, before.comment.is_folded,
     before.comment.is_pinned, before.comment.meta} !=
      {current.visible?, current.entry?, current.state, current.body_version,
       current.comment.is_folded, current.comment.is_pinned, current.comment.meta}
  end

  defp update_article(stats, comment, delta, author, participants) do
    query =
      from(s in ArticleStats,
        where: s.id == ^stats.id and s.comments_count >= ^max(-delta, 0),
        update: [
          inc: [comments_count: ^delta, comments_revision: 1],
          set: [
            comments_participants: ^participants,
            snapshot_at: fragment("date_trunc('second', clock_timestamp())"),
            updated_at: fragment("date_trunc('second', clock_timestamp())")
          ]
        ],
        select: s.comments_participants_count
      )

    query =
      if delta == 0 or participant_in_preview?(stats, author) do
        where(query, [s], s.comments_participants_count >= 0)
      else
        update_participant_count(query, stats.id, comment, delta)
      end

    case Repo.update_all(query, []) do
      {1, [count]} -> {:ok, count - stats.comments_participants_count}
      _ -> {:error, :comment_summary_not_updated}
    end
  end

  defp update_participant_count(query, stats_id, comment, delta) do
    other_comments =
      from(c in effective_comments(),
        where:
          c.article_id == ^comment.article_id and c.author_id == ^comment.author_id and
            c.id != ^comment.id,
        select: 1
      )

    change =
      from(s in ArticleStats,
        where: s.id == ^stats_id,
        select: %{
          id: s.id,
          delta:
            fragment(
              "CASE WHEN ? THEN 0 ELSE ? END",
              exists(subquery(other_comments)),
              type(^delta, :integer)
            )
        }
      )

    from(s in query,
      join: change in "comment_participant_change",
      on: s.id == change.id,
      where: s.comments_participants_count + change.delta >= 0,
      update: [inc: [comments_participants_count: change.delta]]
    )
    |> with_cte("comment_participant_change", as: ^change, materialized: true)
  end

  defp update_root(_article_id, _before, %{comment: %{reply_to_comment_id: nil}}) do
    {:ok, :pass}
  end

  defp update_root(article_id, before, current) do
    root_id = current.comment.root_comment_id

    case Comment
         |> where([c], c.id == ^root_id and c.article_id == ^article_id)
         |> lock("FOR UPDATE")
         |> Repo.one() do
      nil ->
        {:error, :comment_summary_root_missing}

      root ->
        with {:ok, participants} <-
               next_members(root.reply_participants, article_id, root_id, before, current, 4) do
          last_reply_at =
            effective_comments()
            |> where([c], c.article_id == ^article_id and c.root_comment_id == ^root_id)
            |> order_by([c], desc: c.inserted_at, desc: c.id)
            |> limit(1)
            |> select([c], c.inserted_at)
            |> Repo.one()

          updates = [
            inc: [
              replies_count: contribution_delta(before.visible?, current.visible?),
              reply_entries_count: contribution_delta(before.entry?, current.entry?),
              replies_revision: 1
            ],
            set: [reply_participants: participants, last_reply_at: last_reply_at]
          ]

          case Comment |> where([c], c.id == ^root.id) |> Repo.update_all(updates) do
            {1, _} -> {:ok, :pass}
            _ -> {:error, :comment_root_summary_not_updated}
          end
        end
    end
  end

  defp next_members(existing, _article_id, _root_id, before, current, _limit)
       when before.visible? == current.visible? do
    {:ok, existing}
  end

  defp next_members(existing, article_id, root_id, before, current, limit) do
    if is_nil(before.state) and current.visible? do
      user =
        User
        |> where([u], u.id == ^current.comment.author_id)
        |> select([u], struct(u, [:id, :login, :nickname, :avatar]))
        |> Repo.one()

      case user do
        %User{} -> Members.promote(existing, user, limit)
        nil -> {:error, :comment_participant_missing}
      end
    else
      latest =
        effective_comments()
        |> where([c], c.article_id == ^article_id)
        |> scope_root(root_id)
        |> distinct([c], c.author_id)
        |> order_by([c], asc: c.author_id, desc: c.inserted_at, desc: c.id)
        |> select([c], %{author_id: c.author_id, inserted_at: c.inserted_at, id: c.id})

      users =
        from(latest in subquery(latest),
          join: user in User,
          on: user.id == latest.author_id,
          order_by: [desc: latest.inserted_at, desc: latest.id],
          limit: ^limit,
          select: struct(user, [:id, :login, :nickname, :avatar])
        )
        |> Repo.all()

      Members.bounded(users, limit)
    end
  end

  defp scope_root(query, nil), do: query
  defp scope_root(query, root_id), do: where(query, [c], c.root_comment_id == ^root_id)
  defp contribution_delta(before, current), do: flag(current) - flag(before)
  defp flag(true), do: 1
  defp flag(false), do: 0
end
