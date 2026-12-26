defmodule GroupherServer.Jobs.EventHubWake do
  @moduledoc """
  普通来源补扫及消费角色唤醒。持久待办允许下次补扫重试。

      Oban -> EventHub -> EventHubConsume
  """

  use Oban.Worker,
    queue: :cms_outbox,
    max_attempts: 8,
    unique: [period: 60, fields: [:worker, :queue], states: :incomplete]

  alias GroupherServer.{EventHub, Jobs}

  @doc """
  以静态装配生成 Oban 定时任务和独立队列配置。

  ## Examples

      EventHubWake.options(EventHub.registry!(), Application.fetch_env!(:groupher_server, Oban))
  """
  def options(%{events: events}, options) when map_size(events) == 0, do: options

  def options(registry, options) do
    if Enum.all?(registry.listeners, fn {_, listener} -> listener.execution == :interaction end) and
         map_size(registry.listeners) > 0 do
      options
    else
      options
      |> Keyword.update!(:plugins, &schedule/1)
      |> isolated_queue(registry)
    end
  end

  defp schedule(plugins) do
    Enum.map(plugins, fn
      {Oban.Plugins.Cron, options} ->
        {Oban.Plugins.Cron,
         Keyword.update!(options, :crontab, fn jobs ->
           Enum.uniq([{"* * * * *", __MODULE__} | jobs])
         end)}

      plugin ->
        plugin
    end)
  end

  defp isolated_queue(options, registry) do
    if Enum.any?(registry.listeners, fn {_, listener} -> listener.isolated end) do
      Keyword.update!(options, :queues, &Keyword.put(&1, :event_hub_isolated, 1))
    else
      options
    end
  end

  @doc """
  扫描当前装配并登记消费任务。

  ## Examples

      EventHubWake.perform(%Oban.Job{})
  """
  @impl Oban.Worker
  def perform(%Oban.Job{}), do: wake(EventHub.registry!())

  @doc false
  def wake(registry) do
    with {:ok, roles} <- EventHub.sweep(registry) do
      Enum.reduce_while(roles, {:ok, 0}, fn role, {:ok, count} ->
        queue = if role.isolated, do: :event_hub_isolated, else: :cms_outbox

        case Oban.insert(Jobs.EventHubConsume.new(role, queue: queue)) do
          {:ok, %{conflict?: true}} -> {:cont, {:ok, count}}
          {:ok, _} -> {:cont, {:ok, count + 1}}
          {:error, _} = error -> {:halt, error}
        end
      end)
    end
  end
end
