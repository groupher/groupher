defmodule GroupherServer.Subs.Commands.UpdateTopic do
  @moduledoc """
  隔离本人话题条件。原社区授权和域锁先于关系修订、条件写入和回执。

      本人命令 -> Gate -> 规则域 -> 条件与渠道 -> Receipt
  """

  use GroupherServer.CommandPipeline,
    adapter: GroupherServer.CMS.CommandPipelineAdapter

  alias GroupherServer.{Accounts, CMS, Subs}
  alias Accounts.Model.User
  alias CMS.Model.Community

  defmodule Confirmation do
    @moduledoc """
    只保留话题条件与订阅的操作身份，不保存查询正文。

        话题变更 -> Confirmation -> 本人命令回执
    """
    require GroupherServer.CMS

    GroupherServer.CMS.command_confirmation(
      operation: :subs_topic_update,
      data_keys: ["community_id", "subscription_id", "condition_id", "revision", "boundary"],
      field_types: %{
        "community_id" => :integer,
        "subscription_id" => :integer,
        "condition_id" => :integer,
        "revision" => :integer,
        "boundary" => :integer
      }
    )
  end

  @doc "只接受本人在当前社区的单项选择，查询和身份由服务端校验。"
  def execute(
        %Community{} = site,
        %User{id: user_id} = actor,
        command_id,
        %{
          action: action,
          subscription_id: id,
          revision: rev,
          condition_id: condition,
          query: query
        } = params
      )
      when map_size(params) == 5 and is_integer(user_id) and user_id > 0 and
             is_integer(id) and id >= 0 and is_integer(rev) and rev >= 0 and
             is_integer(condition) and condition >= 0 and
             ((action == :select and condition == 0 and is_map(query)) or
                (action in [:pause, :resume, :cancel, :enable_email, :disable_email] and
                   condition > 0 and is_nil(query))) do
    if Subs.Config.topics_enabled?() do
      update(site, params, actor, command_id)
    else
      {:error, :subs_disabled}
    end
  end

  def execute(_, _, _, _), do: {:error, :invalid_subscription_request}

  @pipeline operation: :subs_topic_update,
            confirmation: Confirmation,
            target: :community,
            params: :params

  receipt_pipeline update(community, params, actor, command_id) do
    gate(fn candidate ->
      CMS.authorize_community_subscription_in_transaction(actor, candidate)
    end)

    change(fn canonical, operation_ref ->
      with {:ok, result} <- Subs.Persist.change_topic(canonical.ref, actor.id, params),
           {:ok, _} <-
             Subs.TopicEvents.choice_changed(
               params.action,
               canonical.ref,
               actor.id,
               result,
               operation_ref
             ) do
        {:ok,
         %{
           "community_id" => canonical.id,
           "subscription_id" => result.subscription_id,
           "condition_id" => result.condition_id,
           "revision" => result.revision,
           "boundary" => result.boundary
         }}
      end
    end)

    confirm(fn result -> {:ok, %Confirmation{data: result}} end)

    present(fn confirmation ->
      with {:ok, current} <- Subs.Query.current_topics(community, actor) do
        {:ok, %{receipt: confirmation.data, current: current}}
      end
    end)
  end
end
