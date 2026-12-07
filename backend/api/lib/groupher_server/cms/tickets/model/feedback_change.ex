defmodule GroupherServer.CMS.Tickets.Model.FeedbackChange do
  @moduledoc """
  Durable invalidation intent inserted alongside the original fact. A null user requests reconciliation of the entire source.

      Fact transaction -> durable intent -> source reconciliation
  """
  use Ecto.Schema

  @schema_prefix "cms"
  schema "ticket_feedback_changes" do
    field(:community_id, :integer)
    field(:post_id, Ecto.UUID)
    field(:user_id, :integer)
    field(:ticket_ids, {:array, Ecto.UUID})
    field(:failed, :boolean)
    timestamps(type: :utc_datetime, updated_at: false)
  end
end
