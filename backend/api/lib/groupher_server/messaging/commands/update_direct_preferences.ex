defmodule GroupherServer.Messaging.Commands.UpdateDirectPreferences do
  @moduledoc """
  本人直接提及站内设置。独立验收命令按原 Receipt 重放。

  业务位置：

      本人 -> UpdateDirectPreferences -> Receipt
  """

  use GroupherServer.CommandPipeline, adapter: GroupherServer.CMS.CommandPipelineAdapter
  alias GroupherServer.{Accounts, Messaging}
  alias Accounts.Model.User

  defmodule Confirmation do
    @moduledoc """
    保留原操作结果，重放读取同一份设置凭据。

    业务位置：

        设置命令 -> Confirmation -> 原回执
    """
    require GroupherServer.CMS

    GroupherServer.CMS.command_confirmation(
      operation: :messaging_direct_preferences_update,
      data_keys: ["recipient_id", "enabled", "generation", "operation_ref"],
      field_types: %{
        "recipient_id" => :integer,
        "enabled" => :boolean,
        "generation" => :integer,
        "operation_ref" => :string
      }
    )
  end

  @pipeline operation: :messaging_direct_preferences_update,
            target: :target,
            params: :params,
            confirmation: Confirmation
  receipt_pipeline update(target, params, actor, command_id) do
    gate(fn candidate ->
      Messaging.DirectPreferences.authorize_in_transaction(actor, candidate)
    end)

    change(fn recipient_id, operation_ref ->
      Messaging.DirectPreferences.change_in_transaction(recipient_id, params, operation_ref)
    end)

    confirm(fn result -> {:ok, %Confirmation{data: result}} end)
    present(fn confirmation -> {:ok, confirmation.data} end)
  end

  def execute(
        %User{id: id} = actor,
        command_id,
        %{enabled: enabled, generation: generation} = params
      )
      when is_integer(id) and id > 0 and is_boolean(enabled) and is_integer(generation) and
             generation >= 0 and map_size(params) == 2 do
    if Messaging.DirectPreferences.enabled?() do
      update({:direct_preferences, id}, params, actor, command_id)
    else
      {:error, :direct_preferences_disabled}
    end
  end

  def execute(_, _, _), do: {:error, :invalid_direct_preference}
end
