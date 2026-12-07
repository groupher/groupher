defmodule GroupherServer.CMS.Tickets.Model.FeedbackRow do
  @moduledoc """
  Pagination metadata for the public feedback directory and member queries.

      Scoped public query -> page ordering -> typed feedback rows
  """
  use Ecto.Schema
  use Flop.Schema
  @primary_key false
  @flop_options [
    filterable: [],
    sortable: [:user_ref, :inner_id, :post_id],
    pagination_types: [:page, :first]
  ]
  embedded_schema do
    field(:inner_id, :integer)
    field(:post_id, Ecto.UUID)
    field(:user_ref, :string)
  end
end
