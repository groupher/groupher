defmodule InteractionA0.P42Publication.Publisher do
  @moduledoc "G4 单目标发布观测副本，SQL 与冻结发布路径一致，仅携带实际确认事件 ID。"
  import Ecto.Query
  alias InteractionA0.BackgroundRepo, as: Repo
  alias GroupherServer.CMS.Model.{Article, ArticleUpvote}
  alias InteractionA0.P42Publication.Coverage

  def publish(:g4, target, batch \\ 500, opts \\ []) do
    Repo.transaction(fn ->
      # 独立凭证是 Stats、修复与目标删除之间的互斥点；前台不访问此行。
      Repo.insert_all(
        "a0_boundary_publications",
        [%{article_id: Ecto.UUID.dump!(target), revision: 0, deleted: false}],
        on_conflict: :nothing
      )

      fence =
        Repo.one!(
          from(p in "a0_boundary_publications",
            where: p.article_id == type(^target, Ecto.UUID),
            select: %{revision: p.revision, deleted: p.deleted},
            lock: "FOR UPDATE"
          )
        )

      if hook = opts[:locked], do: hook.()

      if fence.deleted or not Repo.exists?(from(a in Article, where: a.id == ^target)),
        do: Repo.rollback(:deleted)

      selected = select_events(target, batch)

      existing =
        Repo.exists?(
          from(s in "a0_boundary_stats", where: s.article_id == type(^target, Ecto.UUID))
        )

      rebuild = opts[:rebuild] || (fence.revision > 0 and not existing)

      if selected == [] and not rebuild do
        0
      else
        actors = selected |> Enum.map(& &1.actor) |> Enum.uniq()

        facts = from(f in ArticleUpvote, where: f.article_id == ^target)
        facts = if rebuild, do: facts, else: from(f in facts, where: f.user_id in ^actors)
        active = Repo.all(from(f in facts, select: f.user_id))

        removed = actors -- active
        revision = fence.revision + 1

        Repo.insert_all(
          "a0_boundary_stats",
          [%{article_id: Ecto.UUID.dump!(target), count: 0, revision: 0}],
          on_conflict: :nothing
        )

        bitmap =
          if rebuild do
            dynamic([s], fragment("rb64_build(?::bigint[])", ^active))
          else
            dynamic(
              [s],
              fragment(
                "(? - rb64_build(?::bigint[])) | rb64_build(?::bigint[])",
                s.user_ids,
                ^removed,
                ^active
              )
            )
          end

        Repo.update_all(
          from(s in "a0_boundary_stats", where: s.article_id == type(^target, Ecto.UUID)),
          set: [user_ids: bitmap, revision: revision]
        )

        Repo.update_all(
          from(s in "a0_boundary_stats", where: s.article_id == type(^target, Ecto.UUID)),
          set: [count: dynamic([s], fragment("rb64_cardinality(?)", s.user_ids))]
        )

        Repo.update_all(
          from(p in "a0_boundary_publications", where: p.article_id == type(^target, Ecto.UUID)),
          set: [revision: revision]
        )

        Repo.insert_all("a0_boundary_publication_events", [
          %{article_id: Ecto.UUID.dump!(target), revision: revision}
        ])

        ids = Enum.map(selected, & &1.id)

        Repo.update_all(from(t in "a0_boundary_todos", where: t.id in ^ids), set: [done: true])

        Coverage.note(%{
          article: Ecto.UUID.dump!(target),
          revision: revision,
          events: Enum.map(selected, & &1.event_id)
        })

        if hook = opts[:before_commit], do: hook.()
        length(ids)
      end
    end)
  end

  defp select_events(target, limit) do
    Repo.all(
      from(t in "a0_boundary_todos",
        join: e in "a0_boundary_events",
        on: e.id == t.event_id,
        where: t.article_id == type(^target, Ecto.UUID) and t.done == false,
        order_by: t.id,
        limit: ^limit,
        select: %{id: t.id, actor: e.actor_id, event_id: t.event_id},
        lock: "FOR UPDATE"
      )
    )
  end

  def preview(target, opts \\ []) do
    Repo.transaction(fn ->
      p =
        Repo.one!(
          from(p in "a0_boundary_previews",
            where: p.article_id == type(^target, Ecto.UUID),
            select: %{
              requested: p.requested,
              revision: p.revision,
              applied: p.applied,
              members: p.members
            },
            lock: "FOR UPDATE"
          )
        )

      if p.requested > p.applied do
        key =
          struct!(GroupherServer.CMS.Interactions.Model.MemberPreviewBatch,
            article_id: target,
            type: :upvote
          )

        query = GroupherServer.CMS.Interactions.MemberPreviews.Projection.members_query(key)

        snapshots =
          case GroupherServer.CMS.Snapshot.Members.bounded(Repo.all(query), 5) do
            {:ok, users} -> users
            {:error, reason} -> Repo.rollback(reason)
          end

        members =
          Enum.map(snapshots, fn user ->
            %{
              "id" => user.id,
              "user_id" => user.user_id,
              "login" => user.login,
              "nickname" => user.nickname,
              "avatar" => user.avatar
            }
          end)

        changed = members != p.members
        revision = if changed, do: p.revision + 1, else: p.revision
        published_at = DateTime.utc_now()

        Repo.update_all(
          from(p in "a0_boundary_previews", where: p.article_id == type(^target, Ecto.UUID)),
          set: [
            members: members,
            revision: revision,
            applied: p.requested,
            published_at: published_at
          ]
        )

        Repo.insert_all("a0_boundary_preview_publication_events", [
          %{
            article_id: Ecto.UUID.dump!(target),
            generation: p.requested,
            revision: revision,
            changed: changed,
            published_at: published_at
          }
        ])

        Coverage.note(%{
          article: Ecto.UUID.dump!(target),
          generation: p.requested,
          revision: revision,
          changed: changed
        })

        if hook = opts[:before_commit], do: hook.()
      end

      p.requested
    end)
  end
end
