defmodule GroupherServer.CMS.Communities.Tags.Commands.ReindexTagsConfirmation do
  @moduledoc """
  Confirms one cross-group tag reindex with the affected rows and their ordered digest.

      cross-group tag reindex
        -> ReindexTagsConfirmation
        -> Receipt persistence / recovery
  """

  use GroupherServer.CMS.Command.ConfirmationDefinition,
    operation: :tags_reindex_across_groups,
    data_keys: ["thread", "count", "order_digest"],
    field_types: %{
      "thread" => :string,
      "count" => :integer,
      "order_digest" => :string
    }
end
