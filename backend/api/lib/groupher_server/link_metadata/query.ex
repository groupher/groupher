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
        ok_response(location, OpenGraph.parse(html))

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

  defp ok_response(url, %OpenGraph{title: nil, description: nil}) do
    # no useful OG -> treat as failure
    unknown_error_response(url)
  end

  defp ok_response(_url, %OpenGraph{title: nil, description: description} = info)
       when not is_nil(description) do
    {:ok,
     %{title: String.slice(description, 0, 8), description: info.description, image_url: nil}}
  end

  defp ok_response(_url, info) do
    {:ok, %{title: info.title, description: info.description, image_url: info.image}}
  end
end
