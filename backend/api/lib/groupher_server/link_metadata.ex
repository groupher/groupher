defmodule GroupherServer.LinkMetadata do
  @moduledoc """
  Reads external metadata for GraphQL and editor link previews.

      GraphQL or HTTP adapter -> LinkMetadata -> provider metadata
  """

  @doc "Reads Open Graph fields and favicon."
  defdelegate get_open_graph_info(url), to: __MODULE__.Query

  @doc "Reads an editor preview, including metadata for failed fetches."
  defdelegate get_editor_link_preview(url), to: __MODULE__.Query
end
