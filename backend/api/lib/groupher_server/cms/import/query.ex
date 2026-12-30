defmodule GroupherServer.CMS.Import.Query do
  @moduledoc """
  Read-side projection boundaries for Content Import lifecycle state.

      Assets maintenance -> Import.Query -> active import community ids
  """

  import Ecto.Query

  alias GroupherServer.CMS
  alias CMS.Import.Model.Job

  @doc "Returns community ids protected by an active Content Import job."
  @spec active_community_ids() :: Ecto.Query.t()
  def active_community_ids do
    from(job in Job,
      where:
        job.status in [:processing, :applying] or
          (job.status in [:analyzing, :reviewing, :failed] and
             job.expires_at > ^DateTime.utc_now(:second) and
             (job.status != :failed or job.retryable)),
      select: job.community_id
    )
  end
end
