defmodule GroupherServer.CMS.Tickets.FeedbackChanges do
  @moduledoc """
  Records affected public feedback scopes in the fact transaction. Only workers
  serialize by community. Writers append intent without acquiring a board lock.

      Canonical fact transaction -> feedback intent -> coalesced worker
  """
  import Ecto.Query
  alias GroupherServer.{CMS, Jobs, Repo}
  alias CMS.Model.{Article, Comment, CommentReply, Community}
  alias CMS.Tickets.Model.InteractionSource
  alias CMS.Tickets.{FeedbackProjection, Model.FeedbackChange, Model.FeedbackPath}

  @doc "将文章或评论的直接互动投递给引用该来源的 Ticket。"
  def source_changed(%Article{id: id}, user_id), do: enqueue_source(id, user_id)

  def source_changed(%Comment{id: id}, user_id) do
    case Repo.one(from(s in InteractionSource, where: s.comment_id == ^id, select: s.id)) do
      nil -> {:ok, :pass}
      key -> enqueue_source(key, user_id)
    end
  end

  defp enqueue_source(id, user_id) do
    # A new public link is discoverable as soon as its intent commits, including
    # the interval before the first page of its projection is published.
    # The false UPDATE predicate still locks an existing wakeup until commit,
    # so acknowledgement cannot miss this intent. Only a new wakeup is written.
    result =
      Repo.query!(
        """
        WITH paths AS (
          SELECT community_id, ticket_id FROM cms.ticket_feedback_paths WHERE post_id=$1
          UNION
          SELECT community_id, unnest(ticket_ids) FROM cms.ticket_feedback_changes
          WHERE post_id=$1 AND user_id IS NULL
        ), changes AS (
        INSERT INTO cms.ticket_feedback_changes (community_id,post_id,user_id,ticket_ids,failed,inserted_at)
        SELECT community_id,$1,$2,array_agg(ticket_id ORDER BY ticket_id),false,clock_timestamp()
        FROM paths GROUP BY community_id ORDER BY community_id RETURNING community_id,id
        ), wakeups AS (
          INSERT INTO cms.ticket_feedback_wakeups AS w(community_id,post_id,change_id)
          SELECT community_id,$1,id FROM changes ORDER BY community_id
          ON CONFLICT (community_id,post_id) DO UPDATE SET change_id=w.change_id WHERE false
          RETURNING community_id,change_id
        )
        SELECT c.community_id,c.id FROM changes c JOIN wakeups w ON c.id=w.change_id
        """,
        [Ecto.UUID.dump!(id), user_id]
      )

    Enum.reduce_while(result.rows, {:ok, :pass}, fn [community, change], _ ->
      case Jobs.ticket_feedback(community, change) do
        {:ok, _} -> {:cont, {:ok, :pass}}
        error -> {:halt, error}
      end
    end)
  end

  @doc "评论的公开资格改变时，同事务更新被直接回复的评论和该评论自身的绑定。"
  def comment_visibility_changed(comment, previous_state, operation_ref) do
    # 先处理可能需要锁 Ticket 的发布变更，再与普通互动一样追加待办。
    with {:ok, :pass} <- refresh_comment_source(comment, previous_state, operation_ref) do
      reply_changed(comment)
    end
  end

  defp reply_changed(%Comment{root_comment_id: nil}), do: {:ok, :pass}

  defp reply_changed(%Comment{id: id, author_id: author_id}) do
    parent_source =
      from(r in CommentReply,
        join: s in InteractionSource,
        on: s.comment_id == r.reply_to_comment_id,
        where: r.comment_id == ^id,
        select: s.id
      )

    case Repo.one(parent_source) do
      nil -> {:ok, :pass}
      key -> enqueue_source(key, author_id)
    end
  end

  # 新建评论所在事务尚未提交，其他 Ticket 此时不可能已绑定它。
  defp refresh_comment_source(_, nil, _), do: {:ok, :pass}

  defp refresh_comment_source(comment, _previous_state, operation_ref) do
    case Repo.one(from(s in InteractionSource, where: s.comment_id == ^comment.id, select: s.id)) do
      nil ->
        {:ok, :pass}

      key ->
        with {:ok, :pass} <-
               CMS.Tickets.SourceVisibility.update_comment_in_transaction(comment, operation_ref) do
          enqueue_source(key, nil)
        end
    end
  end

  @doc "Refreshes persisted preview fields for this account without moving its cursor."
  def profile_changed(%{id: user_id}) do
    communities =
      Repo.all(
        from(m in CMS.Tickets.Model.FeedbackMember,
          where: m.user_id == ^user_id,
          distinct: true,
          order_by: m.community_id,
          select: m.community_id
        )
      )

    Repo.transact(fn ->
      updated =
        Enum.reduce(communities, 0, fn community_id, total ->
          lock(community_id)

          total + refresh_profile(community_id, user_id) +
            refresh_ticket_previews(community_id, user_id)
        end)

      {:ok, updated}
    end)
  end

  defp refresh_ticket_previews(community_id, user_id) do
    alias CMS.Tickets.Model.{FeedbackMember, FeedbackSummary}

    scopes =
      from(m in FeedbackMember,
        join: p in FeedbackPath,
        on: p.community_id == m.community_id and p.post_id == m.source_post_id,
        where: m.community_id == ^community_id and m.user_id == ^user_id,
        distinct: true,
        select: p.ticket_id
      )
      |> Repo.all()
      |> Enum.map(&FeedbackProjection.ticket/1)

    user = Repo.get!(GroupherServer.Accounts.Model.User, user_id)

    from(s in FeedbackSummary, where: s.community_id == ^community_id and s.scope in ^scopes)
    |> Repo.all()
    |> Enum.count(fn summary ->
      if Enum.any?(summary.preview_users, &(&1.id == user_id)) do
        preview =
          Enum.map(summary.preview_users, fn
            %{id: ^user_id} = item ->
              %{
                item
                | login: user.login,
                  nickname: user.nickname || user.login,
                  avatar: user.avatar
              }

            item ->
              item
          end)

        Repo.update_all(
          from(s in FeedbackSummary,
            where: s.community_id == ^community_id and s.scope == ^summary.scope
          ),
          set: [preview_users: preview]
        )

        true
      else
        false
      end
    end)
  end

  defp refresh_profile(community_id, user_id) do
    Repo.query!(
      """
      UPDATE cms.ticket_feedback_summaries s
         SET preview_users = ARRAY(
           SELECT CASE WHEN (item->>'id')::bigint = $1 THEN item || jsonb_build_object(
             'login', u.login, 'nickname', coalesce(u.nickname,u.login), 'avatar', u.avatar
           ) ELSE item END FROM unnest(s.preview_users) WITH ORDINALITY AS items(item,pos) ORDER BY pos
         )
        FROM account.users u, cms.ticket_feedback_members m
       WHERE m.community_id = $2 AND m.user_id = $1 AND u.id = m.user_id AND
             s.community_id = m.community_id AND s.scope = m.scope AND
             EXISTS (SELECT 1 FROM unnest(s.preview_users) AS item WHERE (item->>'id')::bigint = $1)
      """,
      [user_id, community_id]
    ).num_rows
  end

  def ticket_changed(%Community{id: community_id} = community, ticket_id) do
    with {:ok, paths} <- CMS.Tickets.FeedbackReads.paths(community) do
      current =
        from(p in subquery(paths),
          where: p.ticket_id == ^ticket_id,
          select: %{post_id: p.post_id}
        )

      previous =
        from(p in FeedbackPath,
          where: p.community_id == ^community_id and p.ticket_id == ^ticket_id,
          select: %{post_id: p.post_id}
        )

      pending =
        from(c in FeedbackChange,
          where:
            c.community_id == ^community_id and is_nil(c.user_id) and ^ticket_id in c.ticket_ids,
          select: %{post_id: c.post_id}
        )

      candidates = current |> union(^previous) |> union(^pending)

      Repo.all(from(p in subquery(candidates), order_by: p.post_id, select: p.post_id))
      |> Enum.reduce_while({:ok, :pass}, fn post_id, _ ->
        case enqueue(community_id, post_id, nil, [ticket_id]) do
          {:ok, _} -> {:cont, {:ok, :pass}}
          error -> {:halt, error}
        end
      end)
    end
  end

  def enqueue(community_id, post_id, user_id, ticket_ids) do
    change = %FeedbackChange{
      community_id: community_id,
      post_id: post_id,
      user_id: user_id,
      ticket_ids: Enum.uniq(ticket_ids),
      failed: false
    }

    with {:ok, saved} <- Repo.insert(change),
         {:ok, _job} <- wake(community_id, post_id, saved.id) do
      {:ok, :pass}
    end
  end

  defp wake(community, post, change) do
    result =
      Repo.query!(
        """
        INSERT INTO cms.ticket_feedback_wakeups AS w(community_id,post_id,change_id) VALUES($1,$2,$3)
        ON CONFLICT (community_id,post_id) DO UPDATE SET change_id=w.change_id WHERE false RETURNING change_id
        """,
        [community, Ecto.UUID.dump!(post), change]
      )

    if result.rows == [[change]], do: Jobs.ticket_feedback(community, change), else: {:ok, :pass}
  end

  @doc "Consumes committed changes for one source and re-arms concurrent writes."
  def consume(community_id, change_id) do
    case Repo.get_by(FeedbackChange, community_id: community_id, id: change_id) do
      nil -> {:ok, :pass}
      change -> Repo.transact(fn -> consume_source(change) end, timeout: 120_000)
    end
  end

  defp consume_source(%{community_id: community_id, post_id: post_id}) do
    lock(community_id)

    queue =
      from(c in FeedbackChange, where: c.community_id == ^community_id and c.post_id == ^post_id)

    changes = Repo.all(from(c in queue, order_by: c.id, limit: 128))

    case changes do
      [] ->
        {:ok, :pass}

      changes ->
        community = Repo.get!(Community, community_id)
        actors = Enum.uniq(Enum.map(changes, & &1.user_id))

        with {:ok, _} <-
               FeedbackProjection.refresh(
                 community,
                 post_id,
                 if(nil in actors, do: :all, else: actors)
               ),
             {:ok, _} <- CMS.Tickets.Effects.Cache.feedback_published(community, changes) do
          ids = Enum.map(changes, & &1.id)
          acknowledge(community_id, post_id, ids)
        end
    end
  end

  @doc "Withdraws a completed wakeup just before commit and schedules any remaining events."
  def acknowledge(community_id, post_id, ids) do
    # Producers lock the matching wakeup at the end of their fact transaction.
    # Deleting it waits for those producers. The following READ COMMITTED probe
    # sees their intents. Later producers create their own new wakeup on commit.
    Repo.query!("DELETE FROM cms.ticket_feedback_wakeups WHERE community_id=$1 AND post_id=$2", [
      community_id,
      Ecto.UUID.dump!(post_id)
    ])

    queue =
      from(c in FeedbackChange, where: c.community_id == ^community_id and c.post_id == ^post_id)

    Repo.delete_all(where(queue, [c], c.id in ^ids))

    case Repo.one(select(queue, [c], min(c.id))) do
      nil -> {:ok, :pass}
      next -> with {:ok, _} <- wake(community_id, post_id, next), do: {:ok, :pass}
    end
  end

  @doc "Serializes feedback workers and rebuilds without acquiring business-row locks."
  def lock(community_id) do
    Repo.query!(
      "SELECT pg_advisory_xact_lock(hashtextextended('cms.ticket_feedback:' || $1::text, 0))",
      [to_string(community_id)]
    )

    {:ok, :pass}
  end

  def failed(change_id) do
    Repo.transact(fn ->
      case Repo.get(FeedbackChange, change_id) do
        nil ->
          {:ok, 0}

        change ->
          lock(change.community_id)

          wake =
            Repo.query!(
              "DELETE FROM cms.ticket_feedback_wakeups WHERE change_id=$1 AND community_id=$2 AND post_id=$3",
              [change_id, change.community_id, Ecto.UUID.dump!(change.post_id)]
            )

          # The queue owner represents the source. Every committed request
          # behind a discarded owner must become retryable or terminal together.
          queue =
            from(c in FeedbackChange,
              where: c.community_id == ^change.community_id and c.post_id == ^change.post_id
            )

          if wake.num_rows == 1 do
            {count, _} = Repo.update_all(queue, set: [failed: true])
            {:ok, count}
          else
            {:ok, 0}
          end
      end
    end)
  end
end
