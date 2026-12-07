defmodule GroupherServer.CMS.Tickets.Model.InteractionSource do
  @moduledoc """
  One stable worker key for a source, shared by all its Ticket links.
  Article keys reuse the Article UUID. A comment gets its own key.

      Article UUID or Comment ID -> shared source key -> Ticket updates
  """
  use Ecto.Schema
  @primary_key {:id, Ecto.UUID, source: :post_id, autogenerate: false}
  @schema_prefix "cms"
  schema "ticket_feedback_sources" do
    field(:article_id, Ecto.UUID)
    field(:comment_id, :integer)
  end
end
