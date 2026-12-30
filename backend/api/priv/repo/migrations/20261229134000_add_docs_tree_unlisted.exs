defmodule GroupherServer.Repo.Migrations.AddDocsTreeUnlisted do
  use Ecto.Migration

  @prefix "cms"
  @fields ~w(existence parent_node_id index title href doc_id marker badge hidden)

  def up do
    alter table(:doc_tree_nodes, prefix: @prefix) do
      add(:unlisted, :boolean, null: false, default: false)
    end

    create(
      constraint(:doc_tree_nodes, :docs_tree_unlisted_page_check,
        prefix: @prefix,
        check: "NOT unlisted OR type = 'page'"
      )
    )

    replace_fields(@fields ++ ["unlisted"])
  end

  def down do
    replace_fields(@fields)
    drop(constraint(:doc_tree_nodes, :docs_tree_unlisted_page_check, prefix: @prefix))

    alter table(:doc_tree_nodes, prefix: @prefix) do
      remove(:unlisted)
    end
  end

  defp replace_fields(fields) do
    name = :docs_queue_tree_contributor_field_check
    values = Enum.map_join(fields, ",", &"'#{&1}'")
    drop(constraint(:docs_queue_tree_contributors, name, prefix: @prefix))

    create(
      constraint(:docs_queue_tree_contributors, name,
        prefix: @prefix,
        check: "field_name IN (#{values})"
      )
    )
  end
end
