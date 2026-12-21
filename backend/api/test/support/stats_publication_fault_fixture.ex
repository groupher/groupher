defmodule GroupherServer.Test.StatsPublicationFaultFixture do
  @moduledoc "在 Sandbox 事务内用 PostgreSQL trigger 注入统计写入返回行缺失。"

  use Ecto.Migration
  alias GroupherServer.Repo

  def with_failure(target, operation) do
    target = if target == :all, do: :all, else: Ecto.UUID.cast!(target)
    Process.put({__MODULE__, :target}, target)
    migrate(:up)

    try do
      operation.()
    after
      migrate(:down)
      Process.delete({__MODULE__, :target})
    end
  end

  def up do
    condition =
      case Process.get({__MODULE__, :target}) do
        :all -> "TRUE"
        target -> "NEW.article_id = '#{target}'::uuid"
      end

    # Ecto has no trigger DSL. Execute the DDL through the same sandbox connection.
    execute(
      "CREATE FUNCTION cms.test_stats_publication_fault() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN IF #{condition} THEN RETURN NULL; END IF; RETURN NEW; END; $$"
    )

    execute(
      "CREATE TRIGGER test_stats_publication_fault BEFORE INSERT OR UPDATE ON cms.interaction_reaction_stats FOR EACH ROW EXECUTE FUNCTION cms.test_stats_publication_fault()"
    )
  end

  def down do
    execute("DROP TRIGGER test_stats_publication_fault ON cms.interaction_reaction_stats")
    execute("DROP FUNCTION cms.test_stats_publication_fault()")
  end

  defp migrate(operation) do
    Ecto.Migration.Runner.run(Repo, Repo.config(), 0, __MODULE__, :forward, operation, operation,
      log: false
    )
  end
end
