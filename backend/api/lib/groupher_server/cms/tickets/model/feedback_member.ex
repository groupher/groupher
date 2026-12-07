defmodule GroupherServer.CMS.Tickets.Model.FeedbackMember do
  @moduledoc """
  One distinct public account per source or board, with its current interaction reasons.
  Each Ticket stores its accounts in the bitmap on its feedback summary.

      Effective source facts -> scoped membership -> feedback directory
  """
  use Ecto.Schema

  @schema_prefix "cms"
  @primary_key false
  schema "ticket_feedback_members" do
    field(:community_id, :integer)
    field(:scope, :string)
    field(:source_post_id, Ecto.UUID)
    field(:user_id, :integer)
    field(:user_ref, :string)
    field(:source_count, :integer)
    field(:reasons, {:array, :string})
  end
end
