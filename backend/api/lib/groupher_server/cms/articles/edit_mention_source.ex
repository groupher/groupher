defmodule GroupherServer.CMS.Articles.EditMentionSource do
  @moduledoc """
  用默认 CMS Outbox 承接文章编辑提及，沿用事件合同与验证器。

      编辑原事实 -> 无监听来源 -> CMS Outbox
  """

  @doc false
  defdelegate __event_hub__(), to: GroupherServer.CMS.Articles.EditMention, as: :source_contract
end
