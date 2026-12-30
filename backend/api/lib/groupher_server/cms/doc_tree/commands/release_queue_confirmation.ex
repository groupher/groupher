defmodule GroupherServer.CMS.DocTree.Commands.ReleaseQueueConfirmation do
  @moduledoc """
  Persists the committed Docs Release identity for safe command replay.

      Docs command -> Confirmation -> Command Receipt -> replay result
  """

  use GroupherServer.CMS.Command.ConfirmationDefinition,
    operation: :doc_release_queue,
    data_keys: ["community_id", "collection_id", "release_id", "queue_revision"],
    field_types: %{
      "community_id" => :integer,
      "collection_id" => :string,
      "release_id" => :integer,
      "queue_revision" => :integer
    }
end
