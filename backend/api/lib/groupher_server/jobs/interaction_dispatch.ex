defmodule GroupherServer.Jobs.InteractionDispatch do
  @moduledoc """
  唤醒一次有界的可靠互动派发批次。

      持久源事件 -> Oban -> CMS.dispatch_interaction_events
  """

  use Oban.Worker,
    queue: :interaction_dispatch,
    max_attempts: 8,
    unique: [period: 60, fields: [:worker, :queue], states: :incomplete]

  @doc """
  派发已提交的可靠来源。

  ## Examples

      InteractionDispatch.perform(%Oban.Job{})
  """
  @impl Oban.Worker
  def perform(_job), do: GroupherServer.CMS.dispatch_interaction_events()
end
