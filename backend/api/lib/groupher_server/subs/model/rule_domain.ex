defmodule GroupherServer.Subs.Model.RuleDomain do
  @moduledoc """
  稳定社区引用上的规则边界和 Post 模块生效期。

      社区范围 -> RuleDomain -> 域边界与模块代次
  """

  use Ecto.Schema

  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.subs()
  @primary_key false

  schema "rule_domains" do
    field(:community_ref, :string, primary_key: true)
    field(:boundary, :integer, default: 0)
    field(:post_generation, :integer, default: 1)
    field(:post_enabled_from_boundary, :integer)
    field(:retired_at, :utc_datetime)
  end
end
