defmodule GroupherServer.Messaging.EditInbox do
  @moduledoc """
  消费已核实的文章选版、编辑和标签变化事实。以原操作及独立理由重算展示。

      EditMention 或话题交接 -> EditInbox -> NotificationStore
  """

  alias GroupherServer.{Messaging, Repo}
  alias Messaging.NotificationStore

  @doc "只在原来源事务内归因文章选版、编辑及标签变化。"
  def reconcile_in_transaction(%{source: {type, _, _}, proof: :confirmed} = fact)
      when type in [:edit, :publication, :tag] do
    if Repo.in_transaction?() do
      NotificationStore.reconcile(fact)
    else
      {:error, :transaction_required}
    end
  end
end
