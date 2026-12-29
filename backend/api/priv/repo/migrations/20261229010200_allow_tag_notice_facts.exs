defmodule GroupherServer.Repo.Migrations.AllowTagNoticeFacts do
  @moduledoc "标签变更使用原操作 UUID 和连续文章绑定，回滚时拒绝丢弃已有标签消息。"
  use Ecto.Migration

  @uuid "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"
  @original """
  occurrence_type IN ('publication', 'edit', 'comment', 'interaction',
    'follow', 'request', 'ticket', 'resource_change')
  AND octet_length(occurrence_ref) <= 128 AND occurrence_ref ~ '^[A-Za-z0-9][A-Za-z0-9_./:-]*$'
  AND lower(occurrence_ref) <> 'unknown' AND revision > 0
  AND (occurrence_type NOT IN ('publication', 'edit') OR occurrence_ref ~ '#{@uuid}')
  AND (occurrence_type NOT IN ('comment', 'follow') OR
    (occurrence_ref ~ '^[1-9][0-9]{0,18}$' AND
      (octet_length(occurrence_ref) < 19 OR occurrence_ref COLLATE "C" <= '9223372036854775807')))
  """

  def up do
    replace("""
    (#{@original}) OR
    (occurrence_type = 'tag' AND scope_type = 'binding' AND occurrence_ref ~ '#{@uuid}'
      AND revision > 0)
    """)
  end

  def down, do: replace(@original)

  defp replace(check) do
    drop(constraint(:notice_facts, :notice_facts_occurrence_check, prefix: "messaging"))

    create(
      constraint(:notice_facts, :notice_facts_occurrence_check, prefix: "messaging", check: check)
    )
  end
end
