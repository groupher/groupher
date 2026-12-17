defmodule GroupherServer.CMS.Widgets.Policy do
  @moduledoc """
  Validates public identifiers and canonical, exact HTTPS installation origins.

      Dash origin list -> normalization -> stored HTTPS origins
  """
  @dns_label ~r/\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\z/

  def valid_public_id?(id) when is_binary(id), do: Regex.match?(~r/\Aw_[a-zA-Z0-9_-]{22}\z/, id)
  def valid_public_id?(_), do: false

  def new_public_id, do: "w_" <> Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)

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
