defmodule GroupherServer.CMS.Import.Model.Plan do
  @moduledoc """
  保存每个计划版本的原始 JSON 及摘要。载荷包含任务身份、输入摘要、计划和绑定事实。

      冻结计划及绑定 -> 按任务和版本保存原始载荷 -> 校验摘要后读取
  """
  use Ecto.Schema
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()
  @timestamps_opts [type: :utc_datetime]

  schema "import_plans" do
    field(:job_id, :integer)
    field(:plan_revision, :integer)
    field(:payload, :string)
    field(:digest, :string)
    timestamps()
  end
end
