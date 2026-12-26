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
    with {:ok, event} <- Registry.event(registry, type, version),
         fields = event.required ++ event.optional,
         names = Enum.map(fields, &Atom.to_string/1),
         true <- Map.keys(data) -- names == [],
         true <- Enum.all?(event.required, &Map.has_key?(data, Atom.to_string(&1))),
         true <- Enum.all?(data, fn {_, value} -> scalar?(value) end),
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
      error -> error
    end
  end

  def decode(_, _, _, _, _), do: {:error, :invalid_payload}

  defp valid?(validate, payload) do
    validate.(payload) == true
  rescue
    _ -> false
  end

  defp scalar?(s) when is_binary(s), do: String.valid?(s)

  defp scalar?(n) when is_integer(n) do
    n in -9_223_372_036_854_775_808..9_223_372_036_854_775_807
  end

  defp scalar?(value), do: is_boolean(value)
end
