defmodule GroupherServer.Subs.Commands.UpdateCommunity do
  @moduledoc """
  本人社区站内选择命令。按原关系与修订判断写入，重放只返回原确认和当前有权读取的选择。

      命令 -> Gate -> 域锁和修订 -> Receipt
  """

  use GroupherServer.CommandPipeline,
    adapter: GroupherServer.CMS.CommandPipelineAdapter

  alias GroupherServer.{Accounts, CMS, Subs}
  alias Accounts.Model.User
  alias CMS.Model.Community

  defmodule Confirmation do
    @moduledoc """
    保留原操作结果。当前选项在本人授权后重新读取。

        本人命令 -> Confirmation -> 原凭据和当前选择
    """

    require GroupherServer.CMS

    GroupherServer.CMS.command_confirmation(
      operation: :subs_community_update,
      data_keys: ["community_id", "subscription_id", "revision", "boundary"],
      field_types: %{
        "community_id" => :integer,
        "subscription_id" => :integer,
        "revision" => :integer,
        "boundary" => :integer
      }
    )
  end

  @doc "请求只允许动作、关系 ID 和预期修订，外部不能指定用户或权限。"
  def execute(
        %Community{} = community,
        %User{id: user_id} = actor,
        command_id,
        %{action: action, subscription_id: id, revision: revision} = params
      )
      when map_size(params) == 3 and
             action in [:select, :pause, :resume, :cancel, :enable_email, :disable_email] and
             is_integer(id) and id >= 0 and is_integer(revision) and revision >= 0 and
             is_integer(user_id) and user_id > 0 do
    if Subs.Config.enabled?() do
      update(community, params, actor, command_id)
    else
      {:error, :subs_disabled}
    end
  end

  def execute(_, _, _, _), do: {:error, :invalid_subscription_request}

  @pipeline operation: :subs_community_update,
            confirmation: Confirmation,
            target: :community,
            params: :params

  receipt_pipeline update(community, params, actor, command_id) do
    gate(fn candidate ->
      CMS.authorize_community_subscription_in_transaction(actor, candidate)
    end)

    change(fn canonical, operation_ref -> change(canonical, actor, params, operation_ref) end)
    confirm(fn result -> {:ok, %Confirmation{data: result}} end)

    present(fn confirmation ->
      with {:ok, current} <- Subs.Query.current_for_actor(community, actor) do
        {:ok, %{receipt: confirmation.data, current: current}}
      end
    end)
  end

  defp change(site, actor, params, operation_ref) do
    with {:ok, result} <- Subs.Persist.change(site.ref, actor.id, params),
         {:ok, _} <- project_count(site, params.action),
         {:ok, _} <- Subs.MatchRechecks.choice_changed(params, operation_ref) do
      {:ok,
       %{
         "community_id" => site.id,
         "subscription_id" => result.subscription_id,
         "revision" => result.revision,
         "boundary" => result.boundary
       }}
    end
  end

  defp project_count(site, action) when action in [:select, :cancel] do
    with {:ok, count} <- Subs.Query.count(site.ref) do
      CMS.project_community_subscribers_in_transaction(site, count)
    end
  end

  defp project_count(_, _), do: {:ok, :unchanged}
end
