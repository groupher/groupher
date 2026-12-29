defmodule InteractionA0.BackgroundRepo do
  use Ecto.Repo, otp_app: :groupher_server, adapter: Ecto.Adapters.Postgres
end

Code.require_file("boundary-failures.exs", __DIR__)

defmodule InteractionA0.BackgroundMigration do
  use Ecto.Migration

  def change do
    alter table(:a0_boundary_events) do
      add(:experiment_group, :text, null: false, default: "g2")
      add(:stats_applied, :boolean, null: false, default: false)
    end

    create(
      index(:a0_boundary_events, [:experiment_group, :article_id, :id],
        where: "stats_applied=false"
      )
    )

    create table(:a0_boundary_publications, primary_key: false) do
      add(:article_id, :uuid, primary_key: true)
      add(:revision, :bigint, null: false, default: 0)
      add(:deleted, :boolean, null: false, default: false)
    end

    create table(:a0_boundary_stats, primary_key: false) do
      add(:article_id, :uuid, primary_key: true)
      add(:user_ids, :roaringbitmap64, null: false, default: "{}")
      add(:count, :bigint, null: false, default: 0)
      add(:revision, :bigint, null: false, default: 0)
    end

    create table(:a0_boundary_publication_events) do
      add(:article_id, :uuid, null: false)
      add(:revision, :bigint, null: false)
    end

    create(unique_index(:a0_boundary_publication_events, [:article_id, :revision]))

    create table(:a0_boundary_todos) do
      add(:event_id, references(:a0_boundary_events), null: false)
      add(:article_id, :uuid, null: false)
      add(:done, :boolean, null: false, default: false)
    end

    create(unique_index(:a0_boundary_todos, [:event_id]))
    create(index(:a0_boundary_todos, [:article_id, :id], where: "done=false"))

    create table(:a0_boundary_previews, primary_key: false) do
      add(:article_id, :uuid, primary_key: true)
      add(:requested, :bigint, null: false, default: 0)
      add(:applied, :bigint, null: false, default: 0)
      add(:revision, :bigint, null: false, default: 0)
      add(:members, {:array, :map}, null: false, default: [])
      add(:oldest_at, :timestamptz, null: false)
    end

    create table(:a0_boundary_preview_publication_events) do
      add(:article_id, :uuid, null: false)
      add(:generation, :bigint, null: false)
      add(:revision, :bigint, null: false)
      add(:changed, :boolean, null: false)
      add(:published_at, :timestamptz, null: false)
    end

    create(unique_index(:a0_boundary_preview_publication_events, [:article_id, :generation]))
  end
end

defmodule InteractionA0.Background do
  @moduledoc """
  真实 Fact 上的 G3/G4 后台原型，只操作隔离实验表。

      G3 事件直接批量发布 / G4 原子派发 -> Stats 与独立 Preview -> 领域确认
  """
  import Ecto.Query
  alias InteractionA0.BackgroundRepo, as: Repo
  alias GroupherServer.CMS.Model.{Article, ArticleUpvote}

  def uuid(value) when byte_size(value) == 16, do: Ecto.UUID.load!(value)
  def uuid(value), do: value

  def dispatch(limit \\ 500, target \\ nil) do
    Repo.transaction(fn ->
      query =
        from(e in "a0_boundary_events",
          where: e.experiment_group == "g4" and e.dispatched == false
        )

      query =
        if target,
          do: from(e in query, where: e.article_id == type(^target, Ecto.UUID)),
          else: query

      events =
        Repo.all(
          from(e in query,
            order_by: e.id,
            limit: ^limit,
            select: %{id: e.id, article: e.article_id},
            lock: "FOR UPDATE SKIP LOCKED"
          )
        )

      Repo.insert_all(
        "a0_boundary_todos",
        Enum.map(events, &%{event_id: &1.id, article_id: &1.article, done: false}),
        on_conflict: :nothing
      )

      events
      |> Enum.map(& &1.article)
      |> Enum.uniq()
      |> Enum.sort()
      |> Enum.each(fn article ->
        time = DateTime.utc_now()

        Repo.insert_all(
          "a0_boundary_previews",
          [
            %{
              article_id: article,
              requested: 1,
              applied: 0,
              revision: 0,
              members: [],
              oldest_at: time
            }
          ],
          conflict_target: [:article_id],
          on_conflict:
            from(p in "a0_boundary_previews",
              update: [
                inc: [requested: 1],
                set: [
                  oldest_at:
                    fragment(
                      "CASE WHEN ? = ? THEN ? ELSE ? END",
                      p.requested,
                      p.applied,
                      ^time,
                      p.oldest_at
                    )
                ]
              ]
            )
        )
      end)

      ids = Enum.map(events, & &1.id)

      Repo.update_all(from(e in "a0_boundary_events", where: e.id in ^ids),
        set: [dispatched: true]
      )

      length(ids)
    end)
  end

  def targets(group, limit) when group in [:g2, :g3] do
    name = Atom.to_string(group)

    eligible =
      InteractionA0.ConsumerProgress.eligible(
        from(e in "a0_boundary_events",
          where: e.experiment_group == ^name and e.stats_applied == false
        ),
        "stats"
      )

    Repo.all(
      from(e in eligible,
        group_by: e.article_id,
        order_by: e.article_id,
        limit: ^limit,
        select: e.article_id
      )
    )
    |> Enum.map(&uuid/1)
  end

  def targets(:g4, limit) do
    eligible =
      InteractionA0.ConsumerProgress.eligible(
        from(t in "a0_boundary_todos", where: t.done == false),
        "stats"
      )

    Repo.all(
      from(t in eligible,
        group_by: t.article_id,
        order_by: t.article_id,
        limit: ^limit,
        select: t.article_id
      )
    )
    |> Enum.map(&uuid/1)
  end

  def publish(group, target, batch \\ 500, opts \\ []) do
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

      selected = select_events(group, target, batch)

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

        if group in [:g2, :g3] do
          Repo.update_all(from(e in "a0_boundary_events", where: e.id in ^ids),
            set: [stats_applied: true]
          )
        else
          Repo.update_all(from(t in "a0_boundary_todos", where: t.id in ^ids), set: [done: true])
        end

        if hook = opts[:before_commit], do: hook.()
        length(ids)
      end
    end)
  end

  def rebuild(target), do: publish(:g3, target, 500, rebuild: true)

  defp select_events(group, target, limit) when group in [:g2, :g3] do
    name = Atom.to_string(group)

    Repo.all(
      from(e in "a0_boundary_events",
        where:
          e.experiment_group == ^name and e.article_id == type(^target, Ecto.UUID) and
            e.stats_applied == false,
        order_by: e.id,
        limit: ^limit,
        select: %{id: e.id, actor: e.actor_id},
        lock: "FOR UPDATE"
      )
    )
  end

  defp select_events(:g4, target, limit) do
    Repo.all(
      from(t in "a0_boundary_todos",
        join: e in "a0_boundary_events",
        on: e.id == t.event_id,
        where: t.article_id == type(^target, Ecto.UUID) and t.done == false,
        order_by: t.id,
        limit: ^limit,
        select: %{id: t.id, actor: e.actor_id},
        lock: "FOR UPDATE"
      )
    )
  end

  def preview_targets(limit) do
    eligible =
      InteractionA0.ConsumerProgress.eligible(
        from(p in "a0_boundary_previews", where: p.requested > p.applied),
        "preview"
      )

    Repo.all(
      from(p in eligible,
        order_by: [asc: p.oldest_at, asc: p.article_id],
        limit: ^limit,
        select: p.article_id
      )
    )
    |> Enum.map(&uuid/1)
  end

  def preview(target) do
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
      end

      p.requested
    end)
  end

  def pending(:g3) do
    Repo.aggregate(
      from(e in "a0_boundary_events",
        where: e.experiment_group == "g3" and e.stats_applied == false
      ),
      :count
    )
  end

  def pending(:g4) do
    Repo.aggregate(
      from(e in "a0_boundary_events",
        where: e.experiment_group == "g4" and e.dispatched == false
      ),
      :count
    ) +
      Repo.aggregate(from(t in "a0_boundary_todos", where: t.done == false), :count) +
      Repo.aggregate(from(p in "a0_boundary_previews", where: p.requested > p.applied), :count)
  end
end

defmodule InteractionA0.BackgroundWorker do
  use Oban.Worker,
    queue: :a0_boundary_stats,
    max_attempts: 3,
    unique: [
      period: 60,
      fields: [:worker, :args],
      states: [:available, :scheduled, :executing, :retryable]
    ]

  @impl true
  def perform(%Oban.Job{args: %{"group" => name, "role" => role}}) do
    group =
      case name do
        "g3" -> :g3
        "g4" -> :g4
      end

    case role do
      "dispatcher" ->
        InteractionA0.Background.dispatch()

      "stats" ->
        for target <- InteractionA0.Background.targets(group, 25),
            do:
              InteractionA0.ConsumerProgress.run("stats", target, fn ->
                InteractionA0.Background.publish(group, target)
              end)

      "preview" ->
        for target <- InteractionA0.Background.preview_targets(25),
            do:
              InteractionA0.ConsumerProgress.run("preview", target, fn ->
                InteractionA0.Background.preview(target)
              end)
    end

    :ok
  end
end

defmodule InteractionA0.BackgroundScanner do
  @moduledoc """
  各领域独立唤醒的隔离补扫器，不依赖后续业务输入。

      来源到期 -> Dispatcher / Stats / Preview 独立 Oban 队列 -> 原子领域确认
  """
  use GenServer
  import Ecto.Query
  alias InteractionA0.BackgroundRepo, as: Repo
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)
  @impl true
  def init(opts) do
    send(self(), :scan)
    {:ok, opts}
  end

  @impl true
  def handle_info(:scan, opts) do
    group = Keyword.fetch!(opts, :group)
    roles = if group == :g3, do: [:stats], else: [:dispatcher, :stats, :preview]

    for role <- roles do
      if due?(group, role) do
        queue =
          case role do
            :dispatcher -> :a0_boundary_dispatch
            :stats -> :a0_boundary_stats
            :preview -> :a0_boundary_preview
          end

        %{group: Atom.to_string(group), role: Atom.to_string(role)}
        |> InteractionA0.BackgroundWorker.new(queue: queue)
        |> then(&Oban.insert(:a0_boundary_oban, &1))
      end
    end

    Process.send_after(self(), :scan, Keyword.get(opts, :poll_ms, 50))
    {:noreply, opts}
  end

  defp due?(:g3, :stats) do
    query =
      from(e in "a0_boundary_events",
        where: e.experiment_group == "g3" and e.stats_applied == false
      )

    batch_due?(InteractionA0.ConsumerProgress.eligible(query, "stats"), 200)
  end

  defp due?(:g4, :dispatcher) do
    query =
      from(e in "a0_boundary_events", where: e.experiment_group == "g4" and e.dispatched == false)

    batch_due?(query, 200)
  end

  defp due?(:g4, :stats) do
    Repo.exists?(
      InteractionA0.ConsumerProgress.eligible(
        from(t in "a0_boundary_todos", where: t.done == false),
        "stats"
      )
    )
  end

  defp due?(:g4, :preview) do
    cutoff = DateTime.add(DateTime.utc_now(), -500, :millisecond)

    Repo.exists?(
      InteractionA0.ConsumerProgress.eligible(
        from(p in "a0_boundary_previews",
          where: p.requested > p.applied and p.oldest_at <= ^cutoff
        ),
        "preview"
      )
    )
  end

  defp batch_due?(query, age_ms) do
    # 只查看满批所需上限，不 COUNT 整个积压。
    sample = Repo.all(from(e in query, order_by: e.id, limit: 500, select: e.occurred_at))

    length(sample) == 500 or
      (sample != [] and
         DateTime.diff(DateTime.utc_now(), Enum.min(sample, DateTime), :millisecond) >= age_ms)
  end
end
