defmodule GroupherServer.CMS.Articles.FirstMentionSource do
  @moduledoc """
  关闭直接提及时复用原首发事件合同，交付归属由原事务记录。

      FirstMention -> 原事实装配 -> Outbox
  """

  @doc false
  defdelegate __event_hub__(), to: GroupherServer.CMS.Articles.FirstMention, as: :source_contract
end
