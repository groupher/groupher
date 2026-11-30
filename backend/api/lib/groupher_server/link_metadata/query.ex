defmodule GroupherServer.LinkMetadata.Query do
  @moduledoc """
  Fetches editor metadata with the configured provider and favicon fallback.

      LinkMetadata -> URL validation -> OpenGraph adapter or favicon fallback
  """

  alias Helper.{OgInfo, UrlSafety}

  @doc "Reads Open Graph fields and favicon."
  def get_open_graph_info(url), do: OgInfo.get(url)

  @doc "Reads metadata for the editor link preview."
  def get_editor_link_preview(url) when is_binary(url) do
    case UrlSafety.validate_http_url(url) do
      {:ok, safe_url} -> fetch_opengraph_info(safe_url)
      {:error, _} -> unknown_error_response(url)
    end
  end

  def get_editor_link_preview(_) do
    unknown_error_response("https://example.com/fallback")
  end

  # return editor-js flavor fmt
  # see https://github.com/editor-js/link
  defp fetch_opengraph_info(url) do
    case open_graph_adapter().fetch(url) do
      {:ok, info} ->
        ok_response(url, info)

      {:error, %OpenGraph.Error{} = err} ->
        handle_fetch_error(url, err)
    end
  end

  defp open_graph_adapter do
    Application.get_env(:groupher_server, :open_graph_adapter, OpenGraph)
  end

  # --------
  # Errors covered by the editor fallback.
  # --------

  defp handle_fetch_error(url, %OpenGraph.Error{reason: {:missing_redirect_location, _code}}) do
    unknown_error_response(url)
  end

  defp handle_fetch_error(url, %OpenGraph.Error{reason: {:unexpected_status_code, _code}}) do
    unknown_error_response(url)
  end

  defp handle_fetch_error(url, %OpenGraph.Error{reason: {:request_error, _msg}}) do
    unknown_error_response(url)
  end

  defp handle_fetch_error(url, %OpenGraph.Error{reason: {:unexpected_format, _body}}) do
    unknown_error_response(url)
  end

  defp handle_fetch_error(url, %OpenGraph.Error{}) do
    unknown_error_response(url)
  end

  # --------
  # Fallback metadata shared by failed editor lookups.
  # --------

  defp unknown_error_response(url) do
    image_url =
      case get_open_graph_info(url) do
        {:ok, og} -> og.image || og.favicon || default_favicon(url)
        {:error, _} -> default_favicon(url)
      end

    {:error, %{title: "unknown-error", description: nil, image_url: image_url}}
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
