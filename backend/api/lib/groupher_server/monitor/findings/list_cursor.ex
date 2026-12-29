defmodule GroupherServer.Monitor.Findings.ListCursor do
  @moduledoc """
  将 Findings 列表位置与当前发布集合分开签名，集合换代时明确失效。

      查询身份 + 集合版本 + 位置 -> 签名游标 -> 重载首页
  """
  alias Helper.ORM.Pagi.CursorCodec
  @surface "monitor:findings:list"
  @order %{"fields" => ["group", "value", "time", "id"]}

  def encode(_, _, nil), do: {:ok, nil}

  def encode(binding, version, position) do
    CursorCodec.encode(%{
      surface: @surface,
      order: @order,
      fingerprint: fingerprint(binding),
      cursor: Jason.encode!(%{version: version, position: position_data(position)})
    })
  end

  def decode(_, _, nil), do: {:ok, nil}

  def decode(binding, version, cursor) do
    with {:ok, %{cursor: payload}} <-
           CursorCodec.decode(cursor,
             surface: @surface,
             order: @order,
             fingerprint: fingerprint(binding)
           ),
         {:ok, %{"version" => stored, "position" => position}} <- Jason.decode(payload) do
      if stored == version, do: position(position), else: {:error, :finding_query_snapshot_stale}
    else
      _ -> {:error, :invalid_finding_cursor}
    end
  end

  defp position_data({group, value, time, id}) do
    [group, value, DateTime.to_unix(time, :microsecond), id]
  end

  defp position_data({value, time, id}), do: [value, DateTime.to_unix(time, :microsecond), id]

  defp position([group, value, at, id]) when group in 0..5 do
    with {:ok, {value, time, id}} <- position([value, at, id]) do
      {:ok, {group, value, time, id}}
    end
  end

  defp position([value, at, id]) when is_integer(value) and is_integer(at) do
    with {:ok, time} <- DateTime.from_unix(at, :microsecond), {:ok, id} <- Ecto.UUID.cast(id) do
      {:ok, {value, time, id}}
    else
      _ -> {:error, :invalid_finding_cursor}
    end
  end

  defp position(_), do: {:error, :invalid_finding_cursor}

  defp fingerprint(value) do
    :crypto.hash(:sha256, :erlang.term_to_binary(value, [:deterministic]))
    |> Base.url_encode64(padding: false)
  end
end
