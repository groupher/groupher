defmodule GroupherServer.Jobs.MemberPreviewRecovery do
  @moduledoc """
  Finds due previews abandoned by missing or terminal Oban jobs.

      scheduled recovery -> abandoned due batches -> replacement Oban jobs
  """
  use Oban.Worker, queue: :member_preview, max_attempts: 3

  @doc """
  Runs the scheduled member preview operation.

  ## Examples

      MemberPreviewRecovery.perform(%Oban.Job{})
  """
  @impl Oban.Worker
  def perform(%Oban.Job{}), do: GroupherServer.CMS.recover_member_previews()
end
