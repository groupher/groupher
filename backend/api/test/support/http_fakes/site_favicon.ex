defmodule Helper.TestFakes.SiteFavicon do
  @moduledoc false

  def find_page(url) do
    if Process.get(:trace_og_adapters), do: send(self(), {:favicon_fetch, url})

    case URI.parse(url).host do
      "www.ifanr.com" ->
        {:ok, url, %{body: ifanr_html()}}

      "www.apple.com" ->
        {:ok, url, %{body: apple_html()}}

      "8.8.8.8" ->
        {:ok, url,
         %{
           body: """
           <meta property="og:title" content="Preview title" />
           <meta property="og:image" content="https://8.8.8.8/preview.png" />
           """
         }}

      "36kr.com" ->
        {:ok, url, %{body: kr36_html()}}

      _ ->
        {:error, %Req.TransportError{reason: :timeout}}
    end
  end

  def parse_favicon(_html, location) do
    uri = URI.parse(location)
    "#{uri.scheme}://#{uri.host}/favicon.ico"
  end

  defp ifanr_html do
    """
    <html>
      <head>
        <title>ifake</title>
        <meta property="og:title" content="Ifanr Story" />
        <meta property="og:site_name" content="ifanr" />
      </head>
      <body></body>
    </html>
    """
  end

  defp apple_html do
    """
    <html>
      <head>
        <meta property="og:title" content="Apple" />
        <meta property="og:site_name" content="Apple" />
      </head>
      <body></body>
    </html>
    """
  end

  defp kr36_html do
    """
    <html>
      <head>
        <meta property="og:title" content="36kr News" />
      </head>
      <body></body>
    </html>
    """
  end
end
