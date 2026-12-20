defmodule GroupherServer.Jobs.InteractionConsume do
  @moduledoc """
  唤醒独立互动消费者，每个角色仅登记一个未结清任务。

      Oban -> CMS.consume_interaction -> 目标批量发布
  """

  use Oban.Worker,
    queue: :interaction_stats,
    max_attempts: 8,
    unique: [period: 60, fields: [:worker, :queue, :args], keys: [:role], states: :incomplete]

  @doc """
  消费已登记角色的有界待办。

  ## Examples

      InteractionConsume.perform(%Oban.Job{args: %{"role" => "stats"}})
  """
  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"role" => "stats"}}),
    do: GroupherServer.CMS.consume_interaction(:stats)

  def perform(%Oban.Job{args: %{"role" => "preview"}}),
    do: GroupherServer.CMS.consume_interaction(:preview)

  def perform(%Oban.Job{args: %{"role" => role}})
      when role in [
             "analysis",
             "ticket",
             "achievement",
             "notification",
             "search",
             "cache",
             "ticket_repair",
             "retention"
           ] do
    GroupherServer.CMS.consume_interaction(String.to_existing_atom(role))
  end
end
