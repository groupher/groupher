defmodule GroupherServer.Repo.Migrations.RenameObserverToMonitor do
  use Ecto.Migration
  import Ecto.Query

  @actions ["api.observer.read", "api.observer.platform.read"]

  def up do
    execute("SET LOCAL lock_timeout = '5s'")
    execute("ALTER SCHEMA observer RENAME TO monitor")
    flush()
    identities(:up)
  end

  def down do
    identities(:down)
    execute("SET LOCAL lock_timeout = '5s'")
    execute("ALTER SCHEMA monitor RENAME TO observer")
  end

  # 使用无 Schema 查询，避免不可变迁移依赖后续运行时模型。
  defp identities(direction) do
    for {prefix, table, column} <- [
          {"cms", "passports", :rules},
          {"passport", "global_passports", :permissions}
        ] do
      rows =
        from(row in table,
          prefix: ^prefix,
          select: %{id: row.id, value: field(row, ^column)}
        )

      repo().stream(rows)
      |> Stream.each(fn row ->
        value = rewrite(row.value, direction)

        if value != row.value do
          query = from(record in table, prefix: ^prefix, where: record.id == ^row.id)
          update = [set: [{column, value}]]

          update =
            if table == "global_passports", do: update ++ [inc: [revision: 1]], else: update

          repo().update_all(query, update)
        end
      end)
      |> Stream.run()
    end

    repo().stream(
      from(job in "oban_jobs", select: %{id: job.id, worker: job.worker, args: job.args})
    )
    |> Stream.each(fn job ->
      worker = rewrite(job.worker, direction)
      args = rewrite(job.args, direction)

      if worker != job.worker or args != job.args do
        repo().update_all(from(row in "oban_jobs", where: row.id == ^job.id),
          set: [worker: worker, args: args]
        )
      end
    end)
    |> Stream.run()
  end

  defp rewrite(value, direction) when is_map(value) do
    Enum.reduce(value, %{}, fn {key, item}, acc ->
      target = rewrite(key, direction)

      if target != key and Map.has_key?(value, target) do
        raise Ecto.MigrationError,
              "Monitor identity migration found conflicting authorization keys"
      end

      Map.put(acc, target, rewrite(item, direction))
    end)
  end

  defp rewrite(value, direction) when is_list(value), do: Enum.map(value, &rewrite(&1, direction))

  defp rewrite(value, direction) when is_binary(value) do
    {old, new} = if direction == :up, do: {"Observer", "Monitor"}, else: {"Monitor", "Observer"}

    actions =
      if direction == :up do
        @actions
      else
        Enum.map(@actions, &String.replace(&1, "observer", "monitor"))
      end

    cond do
      value in actions ->
        String.replace(value, String.downcase(old), String.downcase(new))

      value == "GroupherServer.#{old}" ->
        "GroupherServer.#{new}"

      String.starts_with?(value, "GroupherServer.#{old}.") ->
        String.replace_prefix(value, "GroupherServer.#{old}.", "GroupherServer.#{new}.")

      true ->
        value
    end
  end

  defp rewrite(value, _direction), do: value
end
