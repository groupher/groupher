defmodule GroupherServer.CMS.Import.NativePackage.PNG do
  @moduledoc """
  按私有原图服务的 PNG 子集预检。限量解压并校验各行过滤器，原图仍须通过上传授权。

      图片字节 -> 检查 PNG 规格与解压上限 -> 逐行验证过滤器
  """

  @signature <<137, "PNG", 13, 10, 26, 10>>
  @channels %{0 => 1, 2 => 3, 4 => 2, 6 => 4}
  @ancillary ~w(sRGB gAMA pHYs cHRM)

  def supported?(
        <<@signature, 13::32, "IHDR", width::32, height::32, 8, color, 0, 0, 0, crc::32,
          rest::binary>> = bytes
      )
      when width > 0 and height > 0 and width * height <= 8_000_000 and
             is_map_key(@channels, color) and byte_size(bytes) <= 10 * 1024 * 1024 do
    stride = width * Map.fetch!(@channels, color) + 1
    :erlang.crc32(binary_part(bytes, 12, 17)) == crc and chunks(rest, [], 0, stride, height)
  end

  def supported?(_), do: false

  defp chunks(
         <<size::32, type::binary-size(4), data::binary-size(size), crc::32, rest::binary>>,
         blocks,
         count,
         stride,
         height
       )
       when count <= 4_096 do
    cond do
      :erlang.crc32([type, data]) != crc ->
        false

      type == "IDAT" ->
        chunks(rest, [data | blocks], count + 1, stride, height)

      type in @ancillary and count == 0 ->
        chunks(rest, blocks, count, stride, height)

      type == "IEND" and size == 0 and rest == "" and count > 0 ->
        scanlines(Enum.reverse(blocks), stride, stride * height)

      true ->
        false
    end
  end

  defp chunks(_, _, _, _, _), do: false

  defp scanlines(blocks, stride, size) do
    stream = :zlib.open()

    try do
      :ok = :zlib.inflateInit(stream, 15, :error)
      valid = read(stream, blocks, 0, stride, size)
      valid and :zlib.inflateEnd(stream) == :ok
    rescue
      ErlangError -> false
    after
      :zlib.close(stream)
    end
  end

  defp read(stream, input, offset, stride, size) do
    {status, output} = :zlib.safeInflate(stream, input)
    bytes = IO.iodata_to_binary(output)
    next = offset + byte_size(bytes)
    first = rem(stride - rem(offset, stride), stride)

    cond do
      next > size or not filters?(bytes, first, stride) -> false
      status == :finished -> next == size
      status == :continue -> read(stream, [], next, stride, size)
      true -> false
    end
  end

  defp filters?(bytes, index, _) when index >= byte_size(bytes), do: true

  defp filters?(bytes, index, stride) do
    :binary.at(bytes, index) <= 4 and filters?(bytes, index + stride, stride)
  end
end
