defmodule GroupherServer.Search.Model.ExternalAttempt do
  @moduledoc """
  外部搜索请求原始意图、任务身份和确认状态。

      登记请求 -> 标记未知 -> 保存任务号 -> 核对完成
  """
  use Ecto.Schema
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.search()
  @primary_key false
  schema "external_attempts" do
    field(:index_name, :string, primary_key: true)
    field(:operation_ref, Ecto.UUID, primary_key: true)
    field(:suboperation_ref, :string, primary_key: true)
    field(:task_namespace, :string)
    field(:generation, :integer)
    field(:action, Ecto.Enum, values: [:upsert, :delete, :metrics, :settings])
    field(:request_digest, :string)
    field(:task_ref, :string)
    field(:state, Ecto.Enum, values: [:prepared, :submitted, :confirmed, :unknown, :rejected])
    timestamps(type: :utc_datetime)
  end
end
