defmodule GroupherServerWeb.Resolvers.CMS.OpenGraph do
  @moduledoc """
  Adapts OpenGraph metadata requests to the platform metadata reader.

      GraphQL OpenGraph field -> this resolver -> metadata reader
  """

  alias GroupherServer.LinkMetadata

  @doc "Fetches Open Graph metadata for the supplied URL through the platform metadata reader."
  def open_graph_info(_root, %{url: url}, _info) do
    LinkMetadata.get_open_graph_info(url)
  end
end
