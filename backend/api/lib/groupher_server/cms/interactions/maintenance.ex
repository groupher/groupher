defmodule GroupherServer.CMS.Interactions.Maintenance do
  @moduledoc """
  目标生命周期维护互动发布与修复，保持 Fact 权威和消费者独立进度。

      Lifecycle transaction -> Interaction fences / current projections
  """
  import Ecto.Query
  alias GroupherServer.{Accounts, Analysis, CMS, Repo}

  alias CMS.Interactions.{
    Config,
    Projection.AsyncFacts,
    Projection.AsyncStats,
    MemberPreviews
  }

  alias CMS.Interactions.Model.{
    ConsumerProgress,
    ConsumerTodo,
    InteractionEvent,
    StatsPublicationFence,
    ReactionStats,
    MemberPreview
  }

  @doc "在目标删除事务内终止统计与成员预览，并清除其可见投影。"
  def terminate(target_type, ids) when target_type in ["article", "comment"] do
    refs = Enum.map(ids, &to_string/1)
    now = DateTime.utc_now(:second)
    key = if target_type == "article", do: :article_id, else: :comment_id

    progress =
      from(p in ConsumerProgress,
        where:
          p.target_type == ^target_type and p.target_ref in ^refs and
            p.consumer in ["stats", "preview"]
      )

    Repo.all(
      from(p in progress,
        order_by: [p.consumer, p.target_ref, p.type, p.emotion],
        lock: "FOR UPDATE",
        select: p.id
      )
    )

    fences =
      from(f in StatsPublicationFence,
        where: f.target_type == ^target_type and f.target_ref in ^refs
      )

    Repo.update_all(from(f in fences, update: [set: [deletion_revision: f.latest_revision]]),
      set: [deleted: true, repair_required: false, updated_at: now]
    )

    Repo.update_all(from(p in progress, update: [set: [applied: p.requested]]),
      set: [status: :terminated, lease_until: nil, oldest_pending_at: nil, updated_at: now]
    )

    Repo.update_all(
      from(t in ConsumerTodo,
        where:
          t.target_type == ^target_type and t.target_ref in ^refs and t.consumer == "stats" and
            t.status in [:pending, :claimed]
      ),
      set: [status: :terminated, lease_until: nil, completed_at: now, updated_at: now]
    )

    Repo.delete_all(from(s in ReactionStats, where: field(s, ^key) in ^ids))
    Repo.delete_all(from(p in MemberPreview, where: field(p, ^key) in ^ids))

    if target_type == "comment" do
      Repo.delete_all(from(f in CMS.Model.CommentUpvote, where: f.comment_id in ^ids))
      Repo.delete_all(from(f in CMS.Model.CommentUserEmotion, where: f.comment_id in ^ids))
    end

    {:ok, :terminated}
  end

  @doc "在现有身份脱离事务中移除本人 Fact 和可擦除源引用，逐维度登记重建。"
  def detach_identity(user_id) when is_integer(user_id) do
    user =
      Repo.one(
        from(u in GroupherServer.Accounts.Model.User,
          where: u.id == ^user_id,
          lock: "FOR UPDATE"
        )
      )

    case user do
      nil ->
        {:error, :interaction_actor_not_found}

      user ->
        with {:ok, _} <- mark_detached(user),
             {:ok, _} <-
               CMS.Interactions.InboxOrigin.erase_identity(user_id, DateTime.utc_now(:second)),
             {:ok, _} <- preserve_participation(user_id),
             {:ok, _} <- Accounts.detach_interaction_collections(user_id) do
          erase_identity(user_id)
        end
    end
  end

  defp mark_detached(%{interaction_detached_at: nil} = user) do
    user
    |> Ecto.Changeset.change(interaction_detached_at: DateTime.utc_now(:second))
    |> Repo.update()
  end

  defp mark_detached(user), do: {:ok, user}

  defp preserve_participation(user_id) do
    articles =
      Repo.all(
        from(e in InteractionEvent,
          join: article in CMS.Model.Article,
          on: article.id == e.article_ref,
          where:
            e.identity_ref == ^user_id and e.target_type == :article and
              e.type in [:upvote, :emotion] and e.action == :add,
          distinct: true,
          order_by: e.article_ref,
          select: e.article_ref
        )
      )

    Enum.reduce_while(articles, {:ok, :preserved}, fn article, _ ->
      case Analysis.interaction_participant_key(article, user_id) do
        {:ok, key} ->
          Repo.update_all(
            from(e in InteractionEvent,
              where: e.article_ref == ^article and e.identity_ref == ^user_id
            ),
            set: [participant_ref: key]
          )

          {:cont, {:ok, :preserved}}

        {:error, _} = error ->
          {:halt, error}
      end
    end)
  end

  defp erase_identity(user_id) do
    now = DateTime.utc_now(:second)

    Repo.update_all(
      from(e in InteractionEvent,
        where: e.identity_ref == ^user_id or e.author_user_ref == ^user_id,
        update: [
          set: [
            identity_ref:
              fragment(
                "CASE WHEN ? = ? THEN NULL ELSE ? END",
                e.identity_ref,
                ^user_id,
                e.identity_ref
              ),
            author_user_ref:
              fragment(
                "CASE WHEN ? = ? THEN NULL ELSE ? END",
                e.author_user_ref,
                ^user_id,
                e.author_user_ref
              )
          ]
        ]
      ),
      set: [identity_erased_at: now, updated_at: now]
    )

    Repo.update_all(
      from(r in CMS.Interactions.Model.ConsumerRetry, where: r.actor_ref == ^user_id),
      set: [actor_ref: nil]
    )

    Repo.update_all(
      from(c in CMS.Interactions.Model.CollectCredit, where: c.beneficiary_user_ref == ^user_id),
      set: [beneficiary_user_ref: nil, updated_at: now]
    )

    Enum.reduce_while(dimensions(), {:ok, :detached}, fn key, _ ->
      case detach_dimension(user_id, key) do
        {:ok, _} -> {:cont, {:ok, :detached}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp dimensions do
    [
      {"article", "upvote", "fixed"},
      {"article", "collect", "fixed"},
      {"comment", "upvote", "fixed"}
    ] ++
      Enum.map(
        Config.emotions() -- [:upvote, :collect],
        &{"article", "emotion", Atom.to_string(&1)}
      ) ++ Enum.map(Config.comment_emotions(), &{"comment", "emotion", Atom.to_string(&1)})
  end

  defp detach_dimension(user_id, {target_type, type, emotion} = key) do
    dim = AsyncFacts.dimension(target_type, type, emotion)

    rows =
      Repo.all(
        from(f in dim.fact,
          where: f.user_id == ^user_id,
          order_by: f.id,
          limit: 100,
          select: {f.id, field(f, ^dim.field)}
        )
      )

    case rows do
      [] ->
        {:ok, :detached}

      _ ->
        ids = Enum.map(rows, &elem(&1, 0))
        targets = rows |> Enum.map(&elem(&1, 1)) |> Enum.uniq() |> Enum.sort()

        with {:ok, _} <- retire_credits(key, ids) do
          Repo.delete_all(from(f in dim.fact, where: f.id in ^ids))

          result =
            Enum.reduce_while(targets, {:ok, :scheduled}, fn target, _ ->
              ref = to_string(target)

              with {:ok, _} <- AsyncStats.repair(ref, key),
                   {:ok, _} <- MemberPreviews.schedule(ref, key) do
                {:cont, {:ok, :scheduled}}
              else
                {:error, :deleted_target} -> {:cont, {:ok, :scheduled}}
                {:error, _} = error -> {:halt, error}
              end
            end)

          with {:ok, _} <- result, do: detach_dimension(user_id, key)
        end
    end
  end

  defp retire_credits({"article", "collect", "fixed"}, ids) do
    CMS.Interactions.Consumers.Effects.retire_collect_credits(ids)
  end

  defp retire_credits(_key, _ids), do: {:ok, :pass}

  @doc "为文章的全部正式关系登记基于 Fact 的独立统计修复。"
  def rebuild_counts(article) do
    keys =
      [{"article", "upvote", "fixed"}, {"article", "collect", "fixed"}] ++
        Enum.map(
          Config.emotions() -- [:upvote, :collect],
          &{"article", "emotion", Atom.to_string(&1)}
        )

    Enum.reduce_while(keys, {:ok, :pass}, fn key, _ ->
      case Repo.transact_result(fn ->
             with {:ok, _} <- AsyncStats.repair(article.id, key) do
               MemberPreviews.schedule(article.id, key)
             end
           end) do
        {:ok, _} -> {:cont, {:ok, :pass}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end
end
