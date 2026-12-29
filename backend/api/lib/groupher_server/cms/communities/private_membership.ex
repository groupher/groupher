defmodule GroupherServer.CMS.Communities.PrivateMembership do
  @moduledoc """
  由社区所有者授权或撤销成员实例，命令回执固定原成员身份。

      所有者命令 -> 社区授权 -> 成员变更 -> 原回执
  """

  use GroupherServer.CommandPipeline, adapter: GroupherServer.CMS.CommandPipelineAdapter

  alias GroupherServer.CMS
  alias CMS.Communities.PrivateMembers

  defmodule Confirmation do
    @moduledoc """
    原成员实例和变更后的授权边界。

        成员变更 -> 实例与边界 -> 命令重放
    """
    use GroupherServer.CMS.Command.ConfirmationDefinition,
      operation: :community_private_membership,
      data_keys: ["member_id", "boundary"],
      field_types: %{"member_id" => :integer, "boundary" => :integer}
  end

  @doc "只有实际所有者可变更成员，重复请求复核当前权限。"
  def execute(
        site,
        actor,
        command_id,
        %{action: action, boundary: boundary, member_id: id, user_id: user_id} = params
      )
      when map_size(params) == 4 and action in [:private, :grant, :revoke] and
             is_integer(boundary) and is_integer(id) and is_integer(user_id) do
    update(site, params, actor, command_id)
  end

  def execute(_, _, _, _), do: {:error, :invalid_private_membership}

  @pipeline operation: :community_private_membership,
            confirmation: Confirmation,
            target: :community,
            params: :params

  receipt_pipeline update(community, params, actor, command_id) do
    gate(fn candidate -> PrivateMembers.authorize(candidate, actor) end)

    change(fn canonical, operation_ref ->
      with {:ok, result} <- PrivateMembers.change(canonical, params, operation_ref) do
        {:ok, %{"member_id" => result.member_id, "boundary" => result.boundary}}
      end
    end)

    confirm(fn result -> {:ok, %Confirmation{data: result}} end)

    present(fn confirmation ->
      with {:ok, current} <- PrivateMembers.current(community, actor) do
        {:ok, %{receipt: confirmation.data, boundary: current}}
      end
    end)
  end
end
