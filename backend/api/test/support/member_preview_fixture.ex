defmodule GroupherServer.Test.MemberPreviewFixture do
  @moduledoc """
  Runs the scheduled preview jobs for the supplied test comments in their Sandbox transaction.
  """

  import Ecto.Query
  import ExUnit.Assertions
  alias GroupherServer.{CMS, Jobs, Repo}
  alias CMS.Interactions.Model.MemberPreviewBatch

  @doc "Makes these comments' emotion preview batches due and performs their recorded jobs."
  def refresh_emotions!(comments) do
    ids = Enum.map(List.wrap(comments), & &1.id)
    query = from(b in MemberPreviewBatch, where: b.comment_id in ^ids and b.type == :emotion)
    {count, _} = Repo.update_all(query, set: [available_at: DateTime.utc_now()])
    assert count > 0

    for batch <- Repo.all(query) do
      job = Repo.get!(Oban.Job, batch.job_id, prefix: Jobs.member_preview_job_prefix())
      assert {:ok, :pass} = Jobs.MemberPreview.perform(job)
    end
  end
end
