defmodule GroupherServerWeb.Controller.OG do
  @moduledoc """
  Returns Editor.js-compatible Open Graph metadata for a caller-supplied URL.

  The URL is validated against SSRF rules before retrieval; failures return a
  bounded fallback payload instead of exposing the fetch boundary.

  Business position:

      Editor link request
        -> Phoenix router
        -> URL safety validation
        -> Open Graph fetch
        -> Editor.js JSON response
  """
  use GroupherServerWeb, :controller

  alias GroupherServer.LinkMetadata

  def index(conn, params) do
    {result, meta} = LinkMetadata.get_editor_link_preview(params["url"])

    json(conn, %{
      success: if(result == :ok, do: 1, else: 0),
      meta: %{title: meta.title, description: meta.description, image: %{url: meta.image_url}}
    })
  end
end
