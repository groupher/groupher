defmodule Helper.SiteFavicon do
  @moduledoc """
  Discovers icon links in page HTML and probes their content type. `find_page/1`
  validates the initial page URL; `find/1` expects its caller to have done so.
  Redirect destinations are checked before each subsequent page request.

  Business position:

      page HTML -> first icon link -> URL check and HEAD request -> icon or fallback
  """
  alias GroupherServerWeb.ErrorCat
  alias Helper.UrlSafety

  @doc "Checks the page URL, follows validated redirects, and returns `{:ok, final_url, response}` or an error."
  def find_page(url) do
    with {:ok, safe_url} <- UrlSafety.validate_http_url(url) do
      req(safe_url)
    end
  end

  @doc "Returns the discovered icon URL, falling back to `/favicon.ico` at the page location without probing that fallback."
  def parse_favicon(html, location) do
    icon_url = find_from_html(html, location)
    if icon_url, do: icon_url, else: default_path(location)
  end

  @doc "Fetches an already validated page URL and resolves its icon or default `/favicon.ico`. Raises if the page request fails."
  def find(url) do
    {:ok, location, resp} = req(url)

    icon_url = find_from_html(resp.body, location)
    if icon_url, do: icon_url, else: default_path(location)
  end

  @doc "Returns the first icon link's resolved URL if it passes the image probe, otherwise nil."
  def find_from_html(html, url) do
    case detect(html, url) do
      {:ok, icon_url} ->
        if valid_favicon_url?(icon_url), do: icon_url, else: nil

      _ ->
        nil
    end
  end

  @doc "Checks URL safety, then sends a HEAD request and tests whether Content-Type contains `image`."
  def valid_favicon_url?(url) do
    with {:ok, safe_url} <- UrlSafety.validate_http_url(url),
         {:ok, resp} <- head(safe_url) do
      ctype =
        resp.headers
        |> get_header("content-type")

      Regex.match?(~r/image/, ctype)
    else
      _ -> false
    end
  end

  defp req(url, redirects_left \\ 5) do
    with {:ok, resp} <- get(url) do
      headers =
        resp.headers
        |> normalize_headers()

      case {resp.status, List.keyfind(headers, "location", 0)} do
        {status, {"location", location}} when status in 300..399 and redirects_left > 0 ->
          merged_location = merge_location(url, header_value(location))

          case UrlSafety.validate_http_url(merged_location) do
            {:ok, safe_location} -> req(safe_location, redirects_left - 1)
            _ -> {:error, ErrorCat.unsafe_url()}
          end

        {status, nil} when status in 300..399 ->
          {:error, :missing_redirect_location}

        {status, _} when status in 300..399 ->
          {:error, :too_many_redirects}

        _ ->
          {:ok, url, resp}
      end
    end
  end

  defp get(url), do: Req.get(url, redirect: false, receive_timeout: 10_000)
  defp head(url), do: Req.head(url, redirect: false, receive_timeout: 10_000)

  defp merge_location(base_url, location) do
    base_uri = URI.parse(base_url)

    location_uri = URI.parse(location)

    if is_nil(location_uri.scheme) and is_nil(location_uri.host) do
      merged = URI.merge(base_uri, location_uri)
      URI.to_string(merged)
    else
      location
    end
  rescue
    _ -> location
  end

  defp detect(html, url) do
    with {:ok, document} <- Floki.parse_document(html) do
      favicon_url_or_path =
        document
        |> Floki.find("link")
        |> Enum.filter(
          &Regex.match?(~r/^(shortcut )?icon$/i, List.first(Floki.attribute(&1, "rel")) || "")
        )
        |> Enum.flat_map(&Floki.attribute(&1, "href"))
        |> List.first()

      normalize_favicon_url(favicon_url_or_path, url)
    end
  end

  defp normalize_favicon_url(value, _url) when value in [nil, ""], do: {:error, "blank"}

  defp normalize_favicon_url("http" <> _rest = value, _url), do: {:ok, value}

  defp normalize_favicon_url(value, url) do
    case URI.parse(value) do
      %URI{host: nil} = uri -> {:ok, %{URI.parse(url) | path: uri.path} |> URI.to_string()}
      %URI{scheme: nil} = uri -> {:ok, %{uri | scheme: "http"} |> URI.to_string()}
      _uri -> {:error, "unknown uri"}
    end
  end

  defp get_header(headers, key) do
    ctype =
      headers
      |> normalize_headers()
      |> Enum.filter(fn {k, _} -> k == key |> String.downcase() end)

    case ctype do
      [] ->
        ""

      _ ->
        ctype |> hd |> elem(1) |> header_value()
    end
  end

  defp normalize_headers(headers) when is_map(headers) do
    Enum.map(headers, fn {k, v} -> {String.downcase(to_string(k)), v} end)
  end

  defp normalize_headers(headers) when is_list(headers) do
    Enum.map(headers, fn {k, v} -> {String.downcase(to_string(k)), v} end)
  end

  defp header_value([value | _]), do: value
  defp header_value(value), do: value

  defp default_path(url) do
    %{URI.parse(url) | path: "/favicon.ico", query: nil, fragment: nil}
    |> URI.to_string()
  end
end
