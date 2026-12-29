defmodule GroupherServer.EventHub.Payload do
  @moduledoc """
  按已登记字段和领域验证器校验 JSON 标量。

      JSON 字段 -> Registry -> 领域校验
  """

  alias GroupherServer.EventHub
  alias EventHub.Registry

  @doc "从已解码的字符串键恢复声明中的键。领域验证器检查类型、大小和枚举。"
  def decode(registry, type, version, data, validate)
      when is_map(data) and is_function(validate, 1) do
    with {:ok, event} <- Registry.event(registry, type, version) do
      decode_fields(event, data, validate)
    end
  end

  def decode(_, _, _, _, _), do: {:error, :invalid_payload}

  @doc "按已解析的合同恢复字段，供同一写入路径和持久化读回复用。"
  def decode_fields(event, data, validate) when is_map(data) do
    with fields = event.required ++ event.optional,
         true <- map_size(data) <= length(fields),
         names = Enum.map(fields, &Atom.to_string/1),
         true <- Map.keys(data) -- names == [],
         true <- Enum.all?(event.required, &Map.has_key?(data, Atom.to_string(&1))),
         true <- Enum.all?(data, fn {_, value} -> scalar?(value) end),
         true <- bounded?(data),
         payload =
           for(
             field <- fields,
             Map.has_key?(data, Atom.to_string(field)),
             into: %{},
             do: {field, data[Atom.to_string(field)]}
           ),
         true <- valid?(validate, payload) do
      {:ok, payload}
    else
      false -> {:error, :invalid_payload}
      {:error, reason} -> {:error, reason}
    end
  end

  def decode_fields(_, _, _), do: {:error, :invalid_payload}

  # 先限制原始字节，再按实际 JSON 编码检查转义和字段开销。
  defp bounded?(data) do
    bytes =
      Enum.reduce(data, 0, fn {key, value}, total ->
        size = if is_binary(value), do: byte_size(value), else: 0
        total + byte_size(key) + size
      end)

    bytes <= 16_384 and byte_size(Jason.encode!(data)) <= 16_384
  end

  defp valid?(validate, payload) do
    validate.(payload) == true
  rescue
    _ -> false
  end

  defp scalar?(s) when is_binary(s) do
    byte_size(s) <= 16_384 and String.valid?(s) and not String.contains?(s, <<0>>)
  end

  defp scalar?(n) when is_integer(n) do
    n in -9_223_372_036_854_775_808..9_223_372_036_854_775_807
  end

  defp scalar?(value), do: is_boolean(value)
end
