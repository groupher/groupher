defmodule GroupherServer.Messaging.EditInbox do
  @moduledoc """
  消费 CMS 已核实的文章编辑站内事实。以编辑发生与原提及实例重算展示。

      EditMention -> EditInbox -> NotificationStore
  """

  alias GroupherServer.{Messaging, Repo}
  alias Messaging.NotificationStore

  @doc "只在原来源事务内归因文章编辑。"
  def reconcile_in_transaction(%{source: {type, _, _}, proof: :confirmed} = fact)
      when type in [:edit, :publication] do
    if Repo.in_transaction?() do
      NotificationStore.reconcile(fact)
    else
      {:error, :transaction_required}
    end
  end
end
