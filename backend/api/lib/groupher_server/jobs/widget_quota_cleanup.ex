defmodule GroupherServer.Jobs.WidgetQuotaCleanup do
  @moduledoc """
  Expires inactive Widget request counters across all Phoenix instances.

      Oban cron -> CMS cleanup -> expired counter rows
  """
  use Oban.Worker, queue: :default, max_attempts: 3

  @doc """
  Prunes shared request buckets older than the active time windows.

  ## Examples

      perform(%Oban.Job{})
  """
  @impl Oban.Worker
  def perform(_job), do: GroupherServer.CMS.cleanup_widget_quota()
end
