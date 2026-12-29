defmodule GroupherServer.Repo.Migrations.BindTagMatchSources do
  use Ecto.Migration

  def up do
    alter table(:binding_instances, prefix: "cms") do
      add(:tag_revision, :bigint)
    end

    alter table(:binding_match_facts, prefix: "cms") do
      add(:event_id, :uuid)
      add(:actor_id, :bigint)
      add(:rule_boundary, :bigint)
      add(:post_generation, :bigint)
      add(:private_boundary, :bigint)
    end

    create(unique_index(:binding_match_facts, [:event_id], prefix: "cms"))
  end

  def down do
    execute("LOCK TABLE cms.binding_instances, cms.binding_match_facts IN ACCESS EXCLUSIVE MODE")

    execute("""
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM cms.binding_instances WHERE tag_revision IS NOT NULL)
        OR EXISTS (
          SELECT 1 FROM cms.binding_match_facts
          WHERE event_id IS NOT NULL OR actor_id IS NOT NULL OR rule_boundary IS NOT NULL
            OR post_generation IS NOT NULL OR private_boundary IS NOT NULL
        )
        OR EXISTS (SELECT 1 FROM public.event_hub_events WHERE type = 'subs_post_topic_tags')
      THEN
        RAISE EXCEPTION 'tag match sources must be preserved';
      END IF;
    END $$;
    """)

    drop(index(:binding_match_facts, [:event_id], prefix: "cms"))

    alter table(:binding_match_facts, prefix: "cms") do
      remove(:event_id)
      remove(:actor_id)
      remove(:rule_boundary)
      remove(:post_generation)
      remove(:private_boundary)
    end

    alter table(:binding_instances, prefix: "cms") do
      remove(:tag_revision)
    end
  end
end
