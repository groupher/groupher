defmodule GroupherServer.CMS.Interactions.MemberPreviews do
  @moduledoc """
  独立成员预览发布入口，持久化代次并从当前 Fact 读取有界成员。

      ConsumerProgress -> MemberPreviews -> current Fact / MemberPreview
  """
  alias __MODULE__.AsyncPreview

  @doc "登记目标维度修复。"
  defdelegate schedule(target_ref, key), to: AsyncPreview

  @doc "读取可消费任务的存在性。"
  defdelegate pending?(), to: AsyncPreview

  @doc "执行有界消费及租约恢复。"
  defdelegate run(), to: AsyncPreview
end
