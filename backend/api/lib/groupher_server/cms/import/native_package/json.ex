defmodule GroupherServer.CMS.Import.NativePackage.JSON do
  @moduledoc """
  在转成 map 前检查原始 JSON 的属性唯一性、危险键和结构深度。

      原始 JSON -> 检查重复键、危险键和深度 -> 解码结构
  """

  @forbidden ~w(__proto__ constructor prototype)

  def decode(bytes, path) do
    if String.valid?(bytes) do
      parse(bytes, path)
    else
      {:error, %{stage: "archive", reason: "非法 UTF-8", path: path}}
    end
  end

  defp parse(bytes, path) do
    case Jason.decode(bytes, objects: :ordered_objects) do
      {:ok, value} -> unpack(value, path, 0)
      {:error, _} -> {:error, %{stage: "archive", reason: "非法 JSON", path: path}}
    end
  end

  defp unpack(value, path, depth)
       when depth > 128 and (is_list(value) or is_struct(value, Jason.OrderedObject)) do
    {:error, %{stage: "limit", reason: "JSON 深度超限", path: path}}
  end

  defp unpack(value, path, depth)
       when path != "manifest.json" and depth > 64 and
              (is_list(value) or is_struct(value, Jason.OrderedObject)) do
    {:error, %{stage: "limit", reason: "value_too_deep", path: path}}
  end

  defp unpack(%Jason.OrderedObject{values: pairs}, path, depth) do
    Enum.reduce_while(pairs, {:ok, %{}}, fn {key, value}, {:ok, object} ->
      cond do
        key in @forbidden ->
          {:halt, {:error, %{stage: "archive", reason: "危险 JSON 字段", path: path}}}

        Map.has_key?(object, key) ->
          {:halt, {:error, %{stage: "archive", reason: "重复 JSON 字段", path: path}}}

        true ->
          case unpack(value, path, depth + 1) do
            {:ok, parsed} -> {:cont, {:ok, Map.put(object, key, parsed)}}
            error -> {:halt, error}
          end
      end
    end)
  end

  defp unpack(values, path, depth) when is_list(values) do
    Enum.reduce_while(values, {:ok, []}, fn value, {:ok, acc} ->
      case unpack(value, path, depth + 1) do
        {:ok, parsed} -> {:cont, {:ok, [parsed | acc]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, parsed} -> {:ok, Enum.reverse(parsed)}
      error -> error
    end
  end

  defp unpack(value, _path, _depth), do: {:ok, value}

  @doc "链接锚点保留 URL 中 # 之后的原始串。"
  def valid_anchor?(anchor) when is_binary(anchor) do
    anchor != "" and String.valid?(anchor) and
      not Regex.match?(~r/[\s\p{Z}\x{FEFF}\x00-\x1F\x7F#\\]/u, anchor)
  end

  def valid_anchor?(_), do: false

  @doc "按跨端合同使用 UTF-16 码元计量字符串。"
  def units(value) do
    div(byte_size(:unicode.characters_to_binary(value, :utf8, :utf16)), 2)
  end
end
