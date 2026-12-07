defmodule GroupherServer.Jobs.MemberPreview do
  @moduledoc """
  Publishes a coalesced reaction member preview after its debounce window.

      due Oban job -> CMS preview refresh -> committed member list
  """
  use Oban.Worker, queue: :member_preview, max_attempts: 8

  @doc """
  Runs the scheduled member preview operation.

  ## Examples

      MemberPreview.perform(%Oban.Job{args: %{"batch_id" => batch_id}})
  """
  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"batch_id" => batch_id}}) do
    case GroupherServer.CMS.refresh_member_preview(batch_id) do
      {:ok, :early} -> {:snooze, 1}
      result -> result
    end
  end
end
