defmodule GroupherServer.CMS.Tickets.Model.FeedbackPath do
  @moduledoc """
  Last published visibility path for a source on the public board. Used to retract contributions after unlink or deletion.

      Visible TicketSource -> published path -> contribution withdrawal
  """
  use Ecto.Schema

  @schema_prefix "cms"
  @primary_key false
  schema "ticket_feedback_paths" do
    field(:community_id, :integer)
    field(:post_id, Ecto.UUID)
    field(:ticket_id, Ecto.UUID)
  end
end
