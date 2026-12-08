defmodule GroupherServer.CMS.Tickets.Model.FeedbackSummary do
  @moduledoc """
  Exact headcount, bounded public preview and independent membership and directory versions for a feedback scope.

      Scoped members -> count and six previews -> board and Ticket readers
  """
  use Ecto.Schema

  @schema_prefix "cms"
  @primary_key false
  schema "ticket_feedback_summaries" do
    field(:community_id, :integer)
    field(:scope, :string)

    field(:interaction_user_ids, GroupherServer.CMS.Model.Interaction.RoaringBitmap,
      load_in_query: false
    )

    field(:participants_count, :integer)
    field(:membership_revision, :integer)
    field(:relation_revision, :integer)
    embeds_many(:preview_users, GroupherServer.CMS.Model.Embeds.User, on_replace: :delete)
  end
end
