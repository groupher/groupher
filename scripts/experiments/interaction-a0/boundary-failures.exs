defmodule InteractionA0.ConsumerProgressMigration do
  use Ecto.Migration

  def change do
    create table(:a0_boundary_consumer_progress) do
      add(:consumer, :text, null: false)
      add(:article_id, :uuid, null: false)
      add(:generation, :bigint, null: false, default: 0)
      add(:attempts, :integer, null: false, default: 0)
      add(:failed, :boolean, null: false, default: false)
      add(:reason_code, :text)
      add(:available_at, :timestamptz, null: false)
    end

    create(unique_index(:a0_boundary_consumer_progress, [:consumer, :article_id]))
  end
end

defmodule InteractionA0.ConsumerFailureMetricsMigration do
  use Ecto.Migration

  def change do
    alter table(:a0_boundary_consumer_progress) do
      add(:total_failures, :bigint, null: false, default: 0)
    end
  end
end

defmodule InteractionA0.ConsumerProgress do
  @moduledoc """
  隔离 Stats/Preview 的失败与代次凭证；Oban job 只负责唤醒。
  领域发布持同一凭证行锁，成功推进代次；回滚后仅匹配代次可登记失败。
  追加来源不访问此行，因此不会解除 Failed 或重置累计失败次数。
  """
  import Ecto.Query
  alias InteractionA0.BackgroundRepo, as: Repo
  @consumers ["stats", "preview"]

  def eligible(query, consumer) when consumer in @consumers do
    now = DateTime.utc_now()

    from(q in query,
      left_join: p in "a0_boundary_consumer_progress",
      on: p.consumer == ^consumer and p.article_id == q.article_id,
      where: is_nil(p.id) or (p.failed == false and p.available_at <= ^now)
    )
  end

  def run(consumer, target, publish, opts \\ []) when consumer in @consumers do
    ref = make_ref()

    try do
      result =
        Repo.transaction(fn ->
          ensure(consumer, target)
          progress = locked(consumer, target)
          Process.put(ref, progress.generation)

          cond do
            is_integer(opts[:generation]) and opts[:generation] != progress.generation ->
              {:stale_generation, nil}

            progress.failed or not progress.due ->
              {:skipped, nil}

            true ->
              case publish.() do
                {:ok, value} ->
                  # 与领域确认同事务推进，防止较早失败在较新成功后反写状态。
                  Repo.update_all(key(consumer, target),
                    set: [generation: progress.generation + 1, attempts: 0, reason_code: nil]
                  )

                  {:published, value}

                {:error, reason} ->
                  Repo.rollback({:domain_failure, reason})
              end
          end
        end)

      case result do
        {:ok, {:published, value}} ->
          {:ok, value}

        {:ok, {:skipped, _}} ->
          {:ok, :skipped}

        {:ok, {:stale_generation, _}} ->
          {:error, :stale_generation}

        {:error, {:domain_failure, reason}} ->
          record_failure(consumer, target, Process.get(ref), reason)
      end
    rescue
      error ->
        if is_integer(Process.get(ref)) do
          record_failure(consumer, target, Process.get(ref), error)
        else
          reraise error, __STACKTRACE__
        end
    after
      Process.delete(ref)
    end
  end

  def record_failure(consumer, target, generation, reason) when consumer in @consumers do
    Repo.transaction(fn ->
      ensure(consumer, target)
      progress = locked(consumer, target)

      if progress.generation != generation do
        Repo.rollback(:stale_generation)
      else
        attempts = progress.attempts + 1
        failed = permanent?(reason) or attempts >= 3
        delay = min(200, 50 * Integer.pow(2, min(attempts - 1, 8)))

        Repo.update_all(key(consumer, target),
          inc: [total_failures: 1],
          set: [
            attempts: attempts,
            failed: failed,
            generation: generation + 1,
            reason_code: code(reason),
            available_at: DateTime.add(DateTime.utc_now(), delay, :millisecond)
          ]
        )

        %{
          failed: failed,
          attempts: attempts,
          generation: generation + 1,
          reason_code: code(reason)
        }
      end
    end)
    |> case do
      {:ok, status} -> {:error, {:consumer_failure, status}}
      {:error, reason} -> {:error, reason}
    end
  end

  def requeue(consumer, target) when consumer in @consumers do
    Repo.transaction(fn ->
      case Repo.one(from(p in key(consumer, target), select: p.generation, lock: "FOR UPDATE")) do
        nil ->
          Repo.rollback(:not_found)

        generation ->
          Repo.update_all(key(consumer, target),
            set: [
              generation: generation + 1,
              failed: false,
              attempts: 0,
              reason_code: nil,
              available_at: DateTime.utc_now()
            ]
          )

          generation + 1
      end
    end)
  end

  def state(consumer, target) when consumer in @consumers do
    Repo.one(
      from(p in key(consumer, target),
        select: %{
          generation: p.generation,
          attempts: p.attempts,
          total_failures: p.total_failures,
          failed: p.failed,
          reason_code: p.reason_code,
          available_at: p.available_at
        }
      )
    )
  end

  def metrics(targets) do
    rows =
      Repo.all(
        from(p in "a0_boundary_consumer_progress",
          where: p.article_id in type(^targets, {:array, Ecto.UUID}),
          group_by: [p.consumer, p.failed, p.reason_code],
          select: %{
            consumer: p.consumer,
            failed: p.failed,
            reason_code: p.reason_code,
            targets: count(p.id),
            attempts: sum(p.attempts),
            total_failures: type(sum(p.total_failures), :integer)
          }
        )
      )

    %{
      consumers: rows,
      failure_count: Enum.sum(Enum.map(rows, & &1.total_failures)),
      failed_targets: Enum.sum(for r <- rows, r.failed, do: r.targets),
      scope:
        "registered domain failures; process crashes before failure registration belong to Oban job errors"
    }
  end

  defp ensure(consumer, target) do
    Repo.insert_all(
      "a0_boundary_consumer_progress",
      [
        %{
          consumer: consumer,
          article_id: Ecto.UUID.dump!(target),
          generation: 0,
          attempts: 0,
          failed: false,
          available_at: DateTime.utc_now()
        }
      ],
      on_conflict: :nothing
    )
  end

  defp key(consumer, target) do
    from(p in "a0_boundary_consumer_progress",
      where: p.consumer == ^consumer and p.article_id == type(^target, Ecto.UUID)
    )
  end

  defp locked(consumer, target) do
    now = DateTime.utc_now()

    Repo.one!(
      from(p in key(consumer, target),
        select: %{
          generation: p.generation,
          attempts: p.attempts,
          failed: p.failed,
          due: p.available_at <= ^now
        },
        lock: "FOR UPDATE"
      )
    )
  end

  defp permanent?(%Postgrex.Error{postgres: postgres}) do
    postgres[:code] in [
      :check_violation,
      :not_null_violation,
      :invalid_text_representation,
      :undefined_column,
      :undefined_table,
      :datatype_mismatch
    ]
  end

  defp permanent?(:deleted), do: true
  defp permanent?(_), do: false

  defp code(%Postgrex.Error{postgres: postgres}),
    do: to_string(postgres[:code] || :postgres_error)

  defp code(%{__struct__: module}), do: inspect(module)
  defp code(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp code(_), do: "domain_error"
end
