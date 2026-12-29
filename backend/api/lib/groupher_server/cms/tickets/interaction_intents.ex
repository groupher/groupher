defmodule GroupherServer.CMS.Tickets.InteractionIntents do
  @moduledoc """
  Records affected public feedback scopes in the fact transaction. Only workers
  serialize by community. Writers append intent without acquiring a board lock.

      Canonical fact transaction -> feedback intent -> coalesced worker
  """
  import Ecto.Query
  alias GroupherServer.{CMS, Jobs, Repo}
  alias CMS.Model.{Article, Comment, CommentReply, Community}
  alias CMS.Tickets.Model.InteractionSource
  alias CMS.Tickets.{FeedbackProjection, Model.InteractionIntent, Model.FeedbackPath}
  alias Helper.Constant.DBPrefix

  @accounts_prefix DBPrefix.accounts()

  @doc "将文章或评论的直接互动投递给引用该来源的 Ticket。"
  def source_changed(resource, user_id, operation_ref \\ nil, initiator \\ nil)

  def source_changed(%Article{id: id}, user_id, operation_ref, initiator) do
    enqueue_source(id, user_id, operation_ref, initiator)
  end

  def source_changed(%Comment{id: id}, user_id, operation_ref, initiator) do
    case Repo.one(from(s in InteractionSource, where: s.comment_id == ^id, select: s.id)) do
      nil -> {:ok, :pass}
      key -> enqueue_source(key, user_id, operation_ref, initiator)
    end
  end

  @doc "在消费者事务中集合定位实际引用范围，并按当前来源和账号合并变化。"
  def source_changes(events) do
    comment_ids =
      for event <- events,
          event.target_type == :comment,
          do: String.to_integer(event.stable_target_ref)

    comment_keys =
      if comment_ids == [],
        do: %{},
        else:
          Repo.all(
            from(s in InteractionSource,
              where: s.comment_id in ^comment_ids,
              select: {s.comment_id, s.id}
            )
          )
          |> Map.new()

    changes =
      Enum.flat_map(events, fn event ->
        key =
          if event.target_type == :article,
            do: event.article_ref,
            else: Map.get(comment_keys, String.to_integer(event.stable_target_ref))

        if key do
          [
            %{
              source_id: key,
              identity_ref: event.identity_ref,
              operation_ref: event.operation_ref
            }
          ]
        else
          []
        end
      end)

    ids = changes |> Enum.map(& &1.source_id) |> Enum.uniq()

    if ids == [] do
      {:ok, :pass}
    else
      published =
        Repo.all(
          from(p in FeedbackPath,
            where: p.post_id in ^ids,
            select: {p.post_id, p.community_id, p.ticket_id}
          )
        )

      pending =
        Repo.all(
          from(c in InteractionIntent,
            where: c.post_id in ^ids and is_nil(c.user_id),
            select: {c.post_id, c.community_id, c.ticket_ids}
          )
        )
        |> Enum.flat_map(fn {id, community, tickets} ->
          Enum.map(tickets, &{id, community, &1})
        end)

      scopes = Enum.group_by(published ++ pending, fn {id, _community, _ticket} -> id end)

      changes
      |> Enum.uniq_by(&{&1.source_id, &1.identity_ref})
      |> Enum.sort_by(&{&1.source_id, &1.identity_ref})
      |> Enum.reduce_while({:ok, :pass}, fn change, _ ->
        case enqueue_scopes(change, Map.get(scopes, change.source_id, [])) do
          {:ok, _} = result -> {:cont, result}
          {:error, _} = error -> {:halt, error}
        end
      end)
    end
  end

  defp enqueue_scopes(change, scopes) do
    scopes
    |> Enum.group_by(fn {_, community, _} -> community end, &elem(&1, 2))
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.reduce_while({:ok, :pass}, fn {community, tickets}, _ ->
      case enqueue(
             community,
             change.source_id,
             change.identity_ref,
             Enum.uniq(tickets),
             change.operation_ref,
             {:frozen, change.identity_ref}
           ) do
        {:ok, _} = result -> {:cont, result}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp enqueue_source(id, user_id, operation_ref, initiator \\ nil) do
    published =
      from(p in FeedbackPath,
        where: p.post_id == ^id,
        select: %{community_id: p.community_id, ticket_id: p.ticket_id}
      )

    pending =
      Repo.all(
        from(c in InteractionIntent,
          where: c.post_id == ^id and is_nil(c.user_id),
          select: {c.community_id, c.ticket_ids}
        )
      )
      |> Enum.flat_map(fn {community_id, tickets} ->
        Enum.map(tickets, &%{community_id: community_id, ticket_id: &1})
      end)

    (Repo.all(published) ++ pending)
    |> Enum.group_by(& &1.community_id, & &1.ticket_id)
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.reduce_while({:ok, :pass}, fn {community, tickets}, _ ->
      case enqueue(community, id, user_id, tickets, operation_ref, initiator) do
        {:ok, _} -> {:cont, {:ok, :pass}}
        error -> {:halt, error}
      end
    end)
  end

  @doc "评论的公开资格改变时，同事务更新被直接回复的评论和该评论自身的绑定。"
  def comment_visibility_changed(comment, previous_state, operation_ref) do
    # 先处理可能需要锁 Ticket 的发布变更，再与普通互动一样追加待办。
    with {:ok, :pass} <- refresh_comment_source(comment, previous_state, operation_ref),
         {:ok, _} <-
           CMS.Tickets.NoticeFact.participant_changed(comment, previous_state, operation_ref) do
      reply_changed(comment, operation_ref)
    end
  end

  defp reply_changed(%Comment{root_comment_id: nil}, _operation_ref), do: {:ok, :pass}

  defp reply_changed(%Comment{id: id, author_id: author_id}, operation_ref) do
    parent_source =
      from(r in CommentReply,
        join: s in InteractionSource,
        on: s.comment_id == r.reply_to_comment_id,
        where: r.comment_id == ^id,
        select: s.id
      )

    case Repo.one(parent_source) do
      nil -> {:ok, :pass}
      key -> enqueue_source(key, author_id, operation_ref)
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
          enqueue_source(key, nil, operation_ref)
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
        FROM #{@accounts_prefix}.users u, cms.ticket_feedback_members m
       WHERE m.community_id = $2 AND m.user_id = $1 AND u.id = m.user_id AND
             s.community_id = m.community_id AND s.scope = m.scope AND
             EXISTS (SELECT 1 FROM unnest(s.preview_users) AS item WHERE (item->>'id')::bigint = $1)
      """,
      [user_id, community_id]
    ).num_rows
  end

  def ticket_changed(%Community{id: community_id} = community, ticket_id, operation_ref \\ nil) do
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
        from(c in InteractionIntent,
          where:
            c.community_id == ^community_id and is_nil(c.user_id) and ^ticket_id in c.ticket_ids,
          select: %{post_id: c.post_id}
        )

      candidates = current |> union(^previous) |> union(^pending)

      Repo.all(from(p in subquery(candidates), order_by: p.post_id, select: p.post_id))
      |> Enum.reduce_while({:ok, :pass}, fn post_id, _ ->
        case enqueue(community_id, post_id, nil, [ticket_id], operation_ref) do
          {:ok, _} -> {:cont, {:ok, :pass}}
          error -> {:halt, error}
        end
      end)
    end
  end

  def enqueue(community_id, post_id, user_id, ticket_ids, operation_ref \\ nil, initiator \\ nil) do
    change = %InteractionIntent{
      community_id: community_id,
      post_id: post_id,
      user_id: user_id,
      ticket_ids: Enum.uniq(ticket_ids),
      operation_ref: operation_ref,
      initiator_key: initiator_key(initiator, operation_ref),
      failed: false
    }

    with {:ok, saved} <- Repo.insert(change),
         {:ok, _job} <- wake(community_id, post_id, saved.id) do
      {:ok, :pass}
    end
  end

  defp initiator_key({:frozen, nil}, _operation_ref), do: nil
  defp initiator_key({:frozen, id}, _operation_ref), do: Integer.to_string(id)
  defp initiator_key(initiator, operation_ref), do: initiator || initiator_key(operation_ref)

  defp initiator_key(nil), do: nil

  defp initiator_key(operation_ref) do
    Repo.one(
      from(r in CMS.Model.CommandReceipt,
        where: r.operation_ref == ^operation_ref,
        select: r.initiator_key
      )
    )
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

  @doc "为没有活跃任务的持久唤醒重新登记有限工作。"
  def recover_wakeups do
    active =
      from(j in Oban.Job,
        where:
          j.queue == "ticket_feedback" and
            j.state in ["available", "scheduled", "executing", "retryable"],
        where:
          fragment("?->>'change_id'", j.args) == fragment("?::text", parent_as(:wakeup).change_id)
      )

    rows =
      Repo.all(
        from(w in "ticket_feedback_wakeups",
          prefix: "cms",
          as: :wakeup,
          join: i in InteractionIntent,
          on: i.id == w.change_id,
          where: not i.failed and not exists(active),
          order_by: w.change_id,
          limit: 100,
          select: {type(w.community_id, :integer), type(w.change_id, :integer)}
        )
      )

    Enum.reduce_while(rows, {:ok, 0}, fn {community, change}, {:ok, count} ->
      case Jobs.ticket_feedback(community, change) do
        {:ok, _} -> {:cont, {:ok, count + 1}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  @doc "Consumes committed changes for one source and re-arms concurrent writes."
  def consume(community_id, change_id, context \\ %{}) do
    case Repo.get_by(InteractionIntent, community_id: community_id, id: change_id) do
      nil ->
        {:ok, :pass}

      change ->
        case Repo.transact(fn -> consume_source(change, context) end, timeout: 120_000) do
          {:error, {:batch_failed, reason, inputs}} ->
            record_failure(community_id, inputs, context)

            {:error, reason}

          result ->
            result
        end
    end
  end

  defp record_failure(community_id, inputs, context) do
    Repo.transact(fn ->
      CMS.Logs.record_batch(
        community_id,
        inputs,
        Map.put(context, :outcome, "failed"),
        "failed",
        nil
      )
    end)
  rescue
    _exception ->
      require Logger
      Logger.warning("Ticket feedback log could not be persisted")
      {:ok, :dropped}
  end

  defp consume_source(%{community_id: community_id, post_id: post_id}, context) do
    started = System.monotonic_time(:millisecond)
    lock(community_id)
    locked = System.monotonic_time(:millisecond)

    queue =
      from(c in InteractionIntent,
        where: c.community_id == ^community_id and c.post_id == ^post_id
      )

    changes = Repo.all(from(c in queue, order_by: c.id, limit: 128))

    case changes do
      [] ->
        {:ok, :pass}

      changes ->
        process_batch(community_id, post_id, changes, context, started, locked)
    end
  end

  defp process_batch(community_id, post_id, changes, context, started, locked) do
    community = Repo.get!(Community, community_id)
    actors = Enum.uniq(Enum.map(changes, & &1.user_id))
    ids = Enum.map(changes, & &1.id)

    with {:ok, _} <-
           CMS.Logs.record_batch(community_id, changes, context, "lock_wait", locked - started),
         projection_started = System.monotonic_time(:millisecond),
         {:ok, _} <-
           FeedbackProjection.refresh(
             community,
             post_id,
             if(nil in actors, do: :all, else: actors)
           ),
         {:ok, _} <- CMS.Tickets.Effects.Cache.feedback_published(community, changes),
         {:ok, _} <-
           CMS.Logs.record_batch(
             community_id,
             changes,
             context,
             "published",
             System.monotonic_time(:millisecond) - projection_started
           ),
         {:ok, _} <- acknowledge(community_id, post_id, ids) do
      {:ok, :pass}
    else
      {:error, reason} -> {:error, {:batch_failed, reason, changes}}
    end
  rescue
    exception -> {:error, {:batch_failed, Exception.message(exception), changes}}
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
      from(c in InteractionIntent,
        where: c.community_id == ^community_id and c.post_id == ^post_id
      )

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
      case Repo.get(InteractionIntent, change_id) do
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
            from(c in InteractionIntent,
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
