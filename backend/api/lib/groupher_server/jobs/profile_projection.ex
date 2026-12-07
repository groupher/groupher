defmodule GroupherServer.Jobs.ProfileProjection do
  @moduledoc """
  重新投影最新的用户资料。Ticket 反馈与互动头像各自重试。

      已提交的资料变更 -> ProfileProjection -> CMS 公开摘要
  """

  use Oban.Worker,
    queue: GroupherServer.Jobs.Config.queue(:later),
    max_attempts: 8

  alias GroupherServer.CMS

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"user_id" => id, "projection" => "ticket_feedback"}}) do
    CMS.refresh_ticket_feedback_profile(%{id: id})
  end

  def perform(%Oban.Job{args: %{"user_id" => id, "projection" => "member_preview"}}) do
    CMS.refresh_member_preview_profile(%{id: id})
  end
end
