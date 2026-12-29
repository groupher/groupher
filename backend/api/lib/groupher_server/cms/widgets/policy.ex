defmodule GroupherServer.CMS.Widgets.Policy do
  @moduledoc """
  Validates public identifiers and canonical, exact HTTPS installation origins.

      Dash origin list -> normalization -> stored HTTPS origins
  """
  @dns_label ~r/\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\z/

  def valid_public_id?(id) when is_binary(id), do: Regex.match?(~r/\Aw_[a-zA-Z0-9_-]{22}\z/, id)
  def valid_public_id?(_), do: false

  def new_public_id, do: "w_" <> Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)

  def environment(values, true) when is_map(values) do
    clean =
      Enum.filter(values, fn
        {"browser", value} ->
          value in ~w(chrome edge firefox safari other)

        {"os", value} ->
          value in ~w(android ios linux macos windows other)

        {key, value} when key in ["width", "height"] ->
          is_integer(value) and value in 1..65535

        {"appVersion", value} when is_binary(value) ->
          Regex.match?(~r/\A[A-Za-z0-9._+-]{1,64}\z/, value)

        _ ->
          false
      end)

    if clean == [], do: nil, else: Map.new(clean)
  end

  def environment(_, _), do: nil

  def query_keys(values) when is_list(values) and length(values) <= 32 do
    if Enum.all?(values, &valid_query_key?/1) do
      {:ok, values |> Enum.uniq() |> Enum.sort()}
    else
      {:error, "Invalid or sensitive URL parameter name"}
    end
  end

  def query_keys(_), do: {:error, "Expected at most 32 URL parameter names"}

  defp valid_query_key?(key) when is_binary(key) do
    Regex.match?(~r/\A[a-zA-Z][a-zA-Z0-9_-]{0,63}\z/, key) and
      not Regex.match?(
        ~r/token|secret|passw|credential|session|auth|api.?key|signature|^(code|key|sig|state|ticket|jwt)$/i,
        key
      )
  end

  defp valid_query_key?(_), do: false

  def submission_path(path, keys) when is_binary(path) and byte_size(path) <= 4096 do
    with {:ok, %URI{scheme: nil, host: nil, path: "/" <> _ = base, query: query}} <- URI.new(path),
         false <- String.starts_with?(base, "//") or String.contains?(base, "\\") do
      selected = (query || "") |> URI.query_decoder() |> Enum.filter(fn {k, _} -> k in keys end)
      encoded = URI.encode_query(selected)
      {:ok, if(encoded == "", do: base, else: base <> "?" <> encoded)}
    else
      _ -> {:error, :invalid_widget_submission}
    end
  end

  def submission_path(_, _), do: {:error, :invalid_widget_submission}

  def origins(values) when is_list(values) do
    normalized = Enum.map(values, &origin/1) |> Enum.uniq() |> Enum.sort()

    if length(normalized) in 1..10 and nil not in normalized do
      {:ok, normalized}
    else
      {:error, "Enter one to ten distinct HTTPS origins without paths or wildcards."}
    end
  end

  defp origin(value) when is_binary(value) and byte_size(value) <= 300 do
    case URI.new(String.trim(value)) do
      {:ok,
       %URI{
         scheme: "https",
         host: host,
         port: port,
         userinfo: nil,
         path: path,
         query: nil,
         fragment: nil
       }}
      when is_binary(host) and path in [nil, "", "/"] and port in 1..65_535 ->
        host = String.downcase(host)

        case canonical_host(host) do
          nil -> nil
          host when port == 443 -> "https://" <> host
          host -> "https://" <> host <> ":" <> Integer.to_string(port)
        end

      _ ->
        nil
    end
  end

  defp origin(_), do: nil

  defp canonical_host(host) do
    if String.contains?(host, ":") do
      case :inet.parse_ipv6_address(String.to_charlist(host)) do
        {:ok, addr} -> "[" <> to_string(:inet.ntoa(addr)) <> "]"
        _ -> nil
      end
    else
      if byte_size(host) <= 253 and
           Enum.all?(String.split(host, "."), &Regex.match?(@dns_label, &1)) do
        host
      end
    end
  end
end
