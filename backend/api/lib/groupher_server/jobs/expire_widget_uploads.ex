defmodule GroupherServer.Jobs.ExpireWidgetUploads do
  @moduledoc """
  Sweeps expired Widget uploads and leaves object delivery to the Asset Outbox.

      Oban cron -> CMS.expire_widget_uploads -> asset deletion Outbox
  """
  use Oban.Worker, queue: :default, max_attempts: 3

  alias GroupherServer.CMS

  @doc """
  Schedules durable object deletion for one batch of abandoned Widget uploads.

  ## Examples

      perform(%Oban.Job{})
  """
  @impl Oban.Worker
  def perform(_job), do: CMS.expire_widget_uploads(DateTime.utc_now(:second))
end
