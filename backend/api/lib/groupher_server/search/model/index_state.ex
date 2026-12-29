defmodule GroupherServer.Search.Model.IndexState do
  @moduledoc """
  当前索引及重建标识，重建期间禁止普通读写。

      ready -> rebuilding -> 校验通过后切换 rebuild_id
  """

  use Ecto.Schema
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.search()
  @primary_key {:index_name, :string, autogenerate: false}
  schema "index_state" do
    field(:rebuild_id, Ecto.UUID)
    field(:state, Ecto.Enum, values: [:ready, :rebuilding])
    timestamps(type: :utc_datetime)
  end
end
