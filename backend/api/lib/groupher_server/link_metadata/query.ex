defmodule GroupherServer.LinkMetadata.Query do
  @moduledoc """
  Fetches editor metadata with the validated page fetch and favicon fallback.

      LinkMetadata -> validated page fetch -> OpenGraph parser or favicon fallback
  """

  alias Helper.{OgInfo, SiteFavicon}

  @doc "Reads Open Graph fields and favicon."
  def get_open_graph_info(url), do: OgInfo.get(url)

  @doc "Reads metadata for the editor link preview."
  def get_editor_link_preview(url) when is_binary(url) do
    case SiteFavicon.find_page(url) do
      {:ok, location, %{status: status, body: html}}
      when status in 200..299 and is_binary(html) ->
        preview_response(location, html, OpenGraph.parse(html))

      _ ->
        unknown_error_response(url)
    end
  end

  def get_editor_link_preview(_) do
    unknown_error_response("https://example.com/fallback")
  end

  defp unknown_error_response(url) do
    {:error, %{title: "unknown-error", description: nil, image_url: default_favicon(url)}}
  end

  defp default_favicon(url) do
    uri = URI.parse(url)

    %URI{uri | path: "/favicon.ico", query: nil, fragment: nil}
    |> URI.to_string()
  end

  # --------
  # Success responses
  # --------

  defp preview_response(location, html, %OpenGraph{title: nil, description: nil}) do
    image_url = SiteFavicon.parse_favicon(html, location)
    {:error, %{title: "unknown-error", description: nil, image_url: image_url}}
  end

  defp preview_response(_location, _html, %OpenGraph{title: nil, description: description} = info)
       when not is_nil(description) do
    {:ok,
     %{title: String.slice(description, 0, 8), description: info.description, image_url: nil}}
  end

  defp preview_response(_location, _html, info) do
    {:ok, %{title: info.title, description: info.description, image_url: info.image}}
  end
end
