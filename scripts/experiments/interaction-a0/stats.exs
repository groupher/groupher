defmodule InteractionA0.Migration do
  use Ecto.Migration

  def change do
    create table(:a0_facts) do
      add(:target_id, :bigint, null: false)
      add(:actor_id, :bigint, null: false)
      add(:active, :boolean, null: false)
    end

    create(unique_index(:a0_facts, [:target_id, :actor_id]))

    create table(:a0_receipts) do
      add(:actor_id, :bigint, null: false)
      add(:command_id, :uuid, null: false)
      add(:target_id, :bigint, null: false)
      add(:desired, :boolean, null: false)
      add(:changed, :boolean)
    end

    create(unique_index(:a0_receipts, [:actor_id, :command_id]))

    create table(:a0_events) do
      add(:operation_ref, :uuid, null: false)
      add(:target_id, :bigint, null: false)
      add(:actor_id, :bigint, null: false)
      add(:active, :boolean, null: false)
      add(:done, :boolean, null: false, default: false)
      add(:occurred_at, :timestamptz, null: false)
    end

    create(unique_index(:a0_events, [:operation_ref]))
    create(index(:a0_events, [:target_id, :id], where: "done = false"))

    create table(:a0_publications, primary_key: false) do
      add(:target_id, :bigint, primary_key: true)
      add(:revision, :bigint, null: false, default: 0)
      add(:deleted, :boolean, null: false, default: false)
    end

    create table(:a0_stats, primary_key: false) do
      add(:target_id, :bigint, primary_key: true)
      add(:user_ids, :roaringbitmap64, null: false, default: "{}")
      add(:count, :bigint, null: false, default: 0)
      add(:revision, :bigint, null: false, default: 0)
    end

    create table(:a0_published_events) do
      add(:target_id, :bigint, null: false)
      add(:revision, :bigint, null: false)
    end

    create(unique_index(:a0_published_events, [:target_id, :revision]))
  end
end

defmodule InteractionA0.Stats do
  @moduledoc """
  隔离协议原型，不注册到产品运行路径。

      实验命令 -> Fact / Receipt / Event -> 目标互斥 -> Bitmap 与 Count
  """
  import Ecto.Query
  alias GroupherServer.Repo

  # schemaless Ecto 查询显式限定类型，Bitmap 运算保留在 PostgreSQL。
  def write(target, actor, desired, command, opts \\ []) do
    Repo.transaction(fn ->
      {claimed, _} =
        Repo.insert_all(
          "a0_receipts",
          [
            %{
              actor_id: actor,
              command_id: Ecto.UUID.dump!(command),
              target_id: target,
              desired: desired
            }
          ],
          on_conflict: :nothing,
          conflict_target: [:actor_id, :command_id]
        )

      receipt =
        Repo.one!(
          from(r in "a0_receipts",
            where: r.actor_id == ^actor and r.command_id == type(^command, Ecto.UUID),
            select: %{target: r.target_id, desired: r.desired, changed: r.changed},
            lock: "FOR UPDATE"
          )
        )

      if receipt.target != target or receipt.desired != desired do
        Repo.rollback(:intent_conflict)
      end

      if claimed == 0 do
        %{changed: receipt.changed, replay: true}
      else
        if opts[:overloaded], do: Repo.rollback(:overloaded)

        Repo.insert_all("a0_facts", [%{target_id: target, actor_id: actor, active: false}],
          on_conflict: :nothing,
          conflict_target: [:target_id, :actor_id]
        )

        old =
          Repo.one!(
            from(f in "a0_facts",
              where: f.target_id == ^target and f.actor_id == ^actor,
              select: f.active,
              lock: "FOR UPDATE"
            )
          )

        changed = old != desired

        if changed do
          Repo.update_all(
            from(f in "a0_facts", where: f.target_id == ^target and f.actor_id == ^actor),
            set: [active: desired]
          )

          if Keyword.get(opts, :events, true) do
            Repo.insert_all("a0_events", [
              %{
                operation_ref: Ecto.UUID.dump!(command),
                target_id: target,
                actor_id: actor,
                active: desired,
                done: false,
                occurred_at: DateTime.utc_now() |> DateTime.truncate(:second)
              }
            ])
          end
        end

        if opts[:rollback], do: Repo.rollback(:injected_failure)

        Repo.update_all(
          from(r in "a0_receipts",
            where: r.actor_id == ^actor and r.command_id == type(^command, Ecto.UUID)
          ),
          set: [changed: changed]
        )

        %{changed: changed, replay: false}
      end
    end)
  end

  def pending(target) do
    Repo.aggregate(
      from(e in "a0_events", where: e.target_id == ^target and e.done == false),
      :count
    )
  end

  def publish(target, limit, strategy \\ :incremental, opts \\ []) do
    Repo.transaction(fn ->
      # 发布凭证不随 Stats 删除；旧 Worker 与在线修复共用此锁。
      Repo.insert_all("a0_publications", [%{target_id: target, revision: 0, deleted: false}],
        on_conflict: :nothing
      )

      if hook = opts[:before_lock], do: hook.()

      fence =
        Repo.one!(
          from(p in "a0_publications",
            where: p.target_id == ^target,
            select: %{revision: p.revision, deleted: p.deleted},
            lock: "FOR UPDATE"
          )
        )

      if fence.deleted, do: Repo.rollback(:deleted)
      if hook = opts[:locked], do: hook.()

      selected =
        Repo.all(
          from(e in "a0_events",
            where: e.target_id == ^target and e.done == false,
            order_by: e.id,
            limit: ^limit,
            select: %{id: e.id, actor: e.actor_id},
            lock: "FOR UPDATE"
          )
        )

      Repo.insert_all("a0_stats", [%{target_id: target, count: 0, revision: 0}],
        on_conflict: :nothing
      )

      affected = Enum.map(selected, & &1.actor) |> Enum.uniq()

      facts = from(f in "a0_facts", where: f.target_id == ^target and f.active == true)

      facts =
        if strategy == :rebuild, do: facts, else: from(f in facts, where: f.actor_id in ^affected)

      active = Repo.all(from(f in facts, select: type(f.actor_id, :integer)))
      removed = affected -- active

      bitmap =
        if strategy == :rebuild do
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

      revision = fence.revision + 1

      Repo.update_all(from(s in "a0_stats", where: s.target_id == ^target),
        set: [user_ids: bitmap, revision: revision]
      )

      Repo.update_all(from(s in "a0_stats", where: s.target_id == ^target),
        set: [count: dynamic([s], fragment("rb64_cardinality(?)", s.user_ids))]
      )

      Repo.update_all(from(p in "a0_publications", where: p.target_id == ^target),
        set: [revision: revision]
      )

      Repo.insert_all("a0_published_events", [%{target_id: target, revision: revision}])
      ids = Enum.map(selected, & &1.id)
      Repo.update_all(from(e in "a0_events", where: e.id in ^ids), set: [done: true])
      if opts[:rollback], do: Repo.rollback(:injected_publish_failure)
      if hook = opts[:before_commit], do: hook.()
      %{events: length(ids), revision: revision, affected: length(affected)}
    end)
  end

  def snapshot(target) do
    Repo.one(
      from(s in "a0_stats",
        where: s.target_id == ^target,
        select: %{
          count: s.count,
          cardinality: fragment("rb64_cardinality(?)", s.user_ids),
          revision: s.revision,
          members: fragment("rb64_to_array(?)", s.user_ids)
        }
      )
    )
  end

  def measure(run) do
    ref = make_ref()
    owner = self()
    Process.put(ref, [])

    :telemetry.attach(
      ref,
      [:groupher_server, :repo, :query],
      fn _, measurements, metadata, _ ->
        if self() == owner do
          Process.put(ref, [
            {Map.take(measurements, [:query_time, :queue_time, :total_time]),
             Map.take(metadata, [:source, :result])}
            | Process.get(ref, [])
          ])
        end
      end,
      nil
    )

    started = System.monotonic_time(:microsecond)

    try do
      result = run.()
      queries = Process.get(ref, [])

      %{
        result: inspect(result),
        elapsed_us: System.monotonic_time(:microsecond) - started,
        sql_count: length(queries),
        query_us:
          Enum.sum(
            Enum.map(queries, fn {m, _} ->
              System.convert_time_unit(m.query_time || 0, :native, :microsecond)
            end)
          )
      }
    after
      :telemetry.detach(ref)
      Process.delete(ref)
    end
  end
end
