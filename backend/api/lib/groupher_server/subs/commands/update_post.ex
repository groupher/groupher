defmodule GroupherServer.Subs.Commands.UpdatePost do
  @moduledoc """
  隔离测试中的本人 Post 选项。先核对原公开绑定，再写入单项选择，不投影社区人数。

      本人命令 -> CMS Gate -> 原范围与规则域 -> Receipt
  """

  use GroupherServer.CommandPipeline,
    adapter: GroupherServer.CMS.CommandPipelineAdapter

  alias GroupherServer.{Accounts, CMS, Subs}
  alias Accounts.Model.User
  alias CMS.Model.Article

  defmodule Confirmation do
    @moduledoc """
    原操作的订阅身份与规则边界。

        选择变更 -> Confirmation -> 原回执与当前有权读取的选择
    """

    require GroupherServer.CMS

    GroupherServer.CMS.command_confirmation(
      operation: :subs_post_update,
      data_keys: ["scope_ref", "subscription_id", "revision", "boundary"],
      field_types: %{
        "scope_ref" => :integer,
        "subscription_id" => :integer,
        "revision" => :integer,
        "boundary" => :integer
      }
    )
  end

  @doc "只接受公开 Post 的新评论或解答变化选项，用户身份来自当前 actor。"
  def execute(
        %Article{thread: thread, id: target} = post,
        %User{id: user_id} = actor,
        command_id,
        %{
          action: action,
          subscription_id: id,
          revision: revision,
          option: option,
          scope_ref: scope
        } =
          params
      )
      when map_size(params) == 5 and
             action in [:select, :pause, :resume, :cancel, :enable_email, :disable_email] and
             ((thread == :post and option in [:post_comment, :post_solution, :post_reference]) or
                (thread == :ticket and option == :ticket_activity) or
                (thread == :doc and option == :doc_release)) and is_integer(scope) and
             scope > 0 and
             is_integer(id) and id >= 0 and is_integer(revision) and revision >= 0 and
             is_integer(user_id) and user_id > 0 and is_binary(target) do
    if Subs.Config.enabled?() and Subs.Config.publication_enabled?() do
      update(post, params, actor, command_id)
    else
      {:error, :subs_disabled}
    end
  end

  def execute(_, _, _, _), do: {:error, :invalid_subscription_request}

  @pipeline operation: :subs_post_update,
            confirmation: Confirmation,
            target: :article,
            params: :params

  receipt_pipeline update(article, params, actor, command_id) do
    gate(fn candidate ->
      with {:ok, fact} <-
             CMS.authorize_post_subscription_in_transaction(candidate, actor, params.scope_ref),
           true <-
             is_nil(Map.get(fact, :private_boundary)) or
               params.option in [:post_comment, :post_solution, :doc_release, :post_reference] do
        {:ok, fact}
      else
        false -> {:error, :resource_unverified}
        {:error, _} = error -> error
      end
    end)

    change(fn fact, operation_ref ->
      resource = %{scope: fact.scope_ref, target: fact.target_ref, option: params.option}

      with {:ok, result} <-
             Subs.Persist.change_post(fact.community_ref, actor.id, resource, params),
           {:ok, _} <- Subs.MatchRechecks.choice_changed(params, operation_ref) do
        {:ok,
         %{
           "scope_ref" => fact.scope_ref,
           "subscription_id" => result.subscription_id,
           "revision" => result.revision,
           "boundary" => result.boundary
         }}
      end
    end)

    confirm(fn result -> {:ok, %Confirmation{data: result}} end)

    present(fn confirmation ->
      with {:ok, fact} <- CMS.read_post_subscription_scope(article, actor, params.scope_ref),
           {:ok, current} <-
             Subs.Query.current(fact.community_ref, actor.id, fact.scope_ref, params.option) do
        {:ok, %{receipt: confirmation.data, current: current}}
      end
    end)
  end
end
