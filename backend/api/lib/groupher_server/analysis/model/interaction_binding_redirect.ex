defmodule GroupherServer.Analysis.Model.InteractionBindingRedirect do
  @moduledoc """
  记录互动入账前发生的绑定合并，保留冻结来源并将分项指标归到当前绑定。

      Frozen source binding -> current destination binding -> Analysis metric
  """

  use Ecto.Schema
  alias Helper.Constant.DBPrefix
  @schema_prefix DBPrefix.cms()

  @primary_key {:source_binding_ref, :integer, autogenerate: false}
  schema "analysis_interaction_binding_redirects" do
    field(:destination_binding_ref, :integer)
    field(:article_id, Ecto.UUID)
  end
end
