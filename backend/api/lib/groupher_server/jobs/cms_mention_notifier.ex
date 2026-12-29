defmodule GroupherServer.Jobs.CMSMentionNotifier do
  @moduledoc """
  隔离切换前已登记的旧提及唤醒，保留原载荷供对账。

      Oban -> Outbox Workflow -> 停止旧交付
  """

  use Oban.Worker,
    queue: :cms_outbox,
    max_attempts: 8,
    unique: [period: 86_400, keys: [:event_id], states: :incomplete]

  @impl Oban.Worker
  @doc """
  将旧唤醒交给 CMS Outbox 的隔离工作流。

  ## Examples

      perform(%Oban.Job{args: %{"event_id" => event_id}})
  """
  def perform(job), do: GroupherServer.CMS.deliver_outbox(:mention_notification, job)
end
