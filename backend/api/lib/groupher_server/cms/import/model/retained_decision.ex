defmodule GroupherServer.CMS.Import.Model.RetainedDecision do
  @moduledoc """
  按正文映射保存保留决定的完整指纹。再次导入时核对来源和提交后的本地事实。

      保留本地 -> 保存提交后事实 -> 再次预览时验证凭据
  """
  use Ecto.Schema
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()
  @timestamps_opts [type: :utc_datetime]

  schema "import_retained_decisions" do
    field(:content_mapping_id, :integer)
    field(:fingerprint, :map)
    timestamps()
  end
end
