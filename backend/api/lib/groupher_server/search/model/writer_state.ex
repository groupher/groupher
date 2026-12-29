defmodule GroupherServer.Search.Model.WriterState do
  @moduledoc """
  搜索文档写权、远端索引身份和代次。

      索引绑定 -> 写权状态 -> 原代排空和接管
  """
  use Ecto.Schema
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.search()
  @primary_key {:index_name, :string, autogenerate: false}
  schema "writer_state" do
    field(:logical_index, :string)
    field(:task_namespace, :string)
    field(:mode, Ecto.Enum, values: [:legacy, :draining, :owned, :paused])
    field(:generation, :integer)
    field(:operation_ref, Ecto.UUID)
    timestamps(type: :utc_datetime)
  end
end
