defmodule GroupherServer.CMS.Import.Model.Dataset do
  @moduledoc """
  保存任务对应的原始清单字符串及应用阻断项。读取时按任务摘要校验原始字节。

      分析完成 -> 按任务保存原始清单和阻断项 -> 生成预览
  """
  use Ecto.Schema
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()
  @timestamps_opts [type: :utc_datetime]

  schema "import_datasets" do
    field(:job_id, :integer)
    field(:manifest, :string)
    field(:blockers, {:array, :map})
    timestamps()
  end
end
