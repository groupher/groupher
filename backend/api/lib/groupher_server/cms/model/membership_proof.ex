defmodule GroupherServer.CMS.Model.MembershipProof do
  @moduledoc """
  隔离成员证明的域与追加事实。

      社区稳定身份 -> 串行边界 -> 加入、退出或发生凭据
  """

  defmodule Domain do
    @moduledoc """
    绑定社区稳定身份的隔离边界。

        Community -> Domain -> Entry
    """
    use Ecto.Schema

    @schema_prefix "cms"
    @primary_key {:community_id, :integer, autogenerate: false}
    schema "membership_proof_domains" do
      field(:community_ref, :string)
      field(:boundary, :integer, default: 0)
      field(:opened_by_id, :integer)
      field(:authority_id, :integer)
      field(:authority_revision, :integer)
    end
  end

  defmodule Entry do
    @moduledoc """
    原操作的不可变成员或发生凭据。

        grant -> revoke
        occurrence -> 冻结同域边界
    """
    use Ecto.Schema

    @schema_prefix "cms"
    schema "membership_proof_entries" do
      field(:community_id, :integer)
      field(:boundary, :integer)
      field(:operation_ref, Ecto.UUID)
      field(:step_ref, Ecto.UUID)
      field(:actor_id, :integer)
      field(:authority_id, :integer)
      field(:authority_revision, :integer)
      field(:action, Ecto.Enum, values: [:grant, :revoke, :occurrence])
      field(:user_id, :integer)
      field(:membership_id, :integer)
      field(:grant_boundary, :integer)
      field(:occurrence_ref, Ecto.UUID)
    end
  end
end
