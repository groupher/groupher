defmodule GroupherServer.CMS.Import.Model.Archive do
  @moduledoc """
  登记已通过上传验证的归档引用、摘要和过期时间。创建任务时须匹配原操作者与社区。

      上传回执 -> 绑定社区、操作者和来源键 -> 创建任务时验证有效期
  """
  use Ecto.Schema
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()
  @timestamps_opts [type: :utc_datetime]

  schema "import_archives" do
    field(:community_id, :integer)
    field(:actor_id, :integer)
    field(:source_key, :string)
    field(:artifact_ref, :string)
    field(:digest, :string)
    field(:expires_at, :utc_datetime)
    timestamps()
  end
end
