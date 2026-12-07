defmodule Helper.ORM.ConnectionConfig do
  @moduledoc """
  Normalizes database URL options that require typed Postgrex values.

      DATABASE_URL -> remove string channel_binding -> typed Repo option -> Postgrex

  Removing the channel-binding parameter prevents Ecto from overriding the typed
  option. Credentials and other accepted URL parameters remain in the URL.
  If the URL has an `ssl` parameter, it must be `true` to preserve the production
  Repo's verified TLS.
  """

  @bindings %{"disable" => :disable, "prefer" => :prefer, "require" => :require}

  @doc """
  Returns a Repo URL and optional typed channel-binding policy.

  ## Examples

      iex> Helper.ORM.ConnectionConfig.from_url("ecto://localhost/example?channel_binding=require")
      {:ok, [url: "ecto://localhost/example", channel_binding: :require]}
  """
  @spec from_url(term()) :: {:ok, keyword()} | {:error, atom()}
  def from_url(url) when is_binary(url) do
    with {:ok, uri} <- URI.new(url),
         true <- is_binary(uri.host),
         {:ok, query} <- verified_tls_query(uri.query) do
      {bindings, remaining} =
        Enum.split_with(query, fn {key, _value} -> key == "channel_binding" end)

      case bindings do
        [] ->
          {:ok, [url: url]}

        [{"channel_binding", value}] when is_map_key(@bindings, value) ->
          query = if remaining == [], do: nil, else: URI.encode_query(remaining)
          normalized_url = URI.to_string(%{uri | query: query})
          {:ok, [url: normalized_url, channel_binding: Map.fetch!(@bindings, value)]}

        _ ->
          {:error, :invalid_channel_binding}
      end
    else
      {:error, :invalid_database_ssl} = error -> error
      _ -> {:error, :invalid_database_url}
    end
  end

  def from_url(_), do: {:error, :invalid_database_url}

  defp verified_tls_query(query_string) do
    query = Enum.to_list(URI.query_decoder(query_string || ""))

    if Enum.any?(query, fn {key, value} -> key == "ssl" and value != "true" end) do
      {:error, :invalid_database_ssl}
    else
      {:ok, query}
    end
  end
end
