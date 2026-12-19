defmodule GroupherServer.Monitor.Findings.Cursor do
  @moduledoc """
  将游标绑定到已授权范围、排序和筛选条件。

      Authorized query binding -> cursor -> stable page position
  """

  alias Helper.ORM.Pagi.CursorCodec

  @surface "monitor:findings"
  @order %{"fields" => ["position", "time", "id"]}

  @doc "为查询尾项生成已签名的游标。空页没有游标。"
  def encode(_, nil), do: {:ok, nil}

  def encode(binding, {rank, position, time, id}) do
    encode_payload(binding, [rank, position, DateTime.to_unix(time, :microsecond), id])
  end

  def encode(binding, {position, time, id}) do
    encode_payload(binding, [position, DateTime.to_unix(time, :microsecond), id])
  end

  defp encode_payload(binding, fields) do
    CursorCodec.encode(%{
      cursor: Jason.encode!(fields),
      surface: @surface,
      order: @order,
      fingerprint: fingerprint(binding)
    })
  end

  @doc "验证游标签名和查询归属，并恢复 UTC 时间及公开标识。"
  def decode(_binding, nil), do: {:ok, nil}

  def decode(binding, cursor) when is_binary(cursor) and byte_size(cursor) <= 2048 do
    with {:ok, %{cursor: payload}} <-
           CursorCodec.decode(cursor,
             surface: @surface,
             order: @order,
             fingerprint: fingerprint(binding)
           ),
         {:ok, fields} <- Jason.decode(payload) do
      decode_position(fields)
    else
      _ -> {:error, :invalid_finding_cursor}
    end
  end

  def decode(_, _), do: {:error, :invalid_finding_cursor}

  @doc "绑定一次普通检测、人工处置及关闭后复查采用的窗口。"
  def snapshot_token(finding) do
    fingerprint(
      {finding.finding_id, finding.detector_version, finding.status_version, finding.window_from,
       finding.window_until, finding.ingested_before, finding.history_until,
       finding.history_ingested_before, finding.recurrence_release, finding.recurrence_from,
       finding.recurrence_until, finding.recurrence_ingested_before,
       Enum.sort(finding.evidence_refs), finding.recurrence_snapshot}
    )
  end

  defp decode_position([rank, position, timestamp, id]) when is_integer(rank) and rank in 0..5 do
    with {:ok, {position, time, id}} <- decode_position([position, timestamp, id]) do
      {:ok, {rank, position, time, id}}
    end
  end

  defp decode_position([n, timestamp, id]) when is_integer(n) and is_integer(timestamp) do
    with {:ok, time} <- DateTime.from_unix(timestamp, :microsecond),
         {:ok, id} <- cursor_id(id) do
      {:ok, {n, time, id}}
    else
      _ -> {:error, :invalid_finding_cursor}
    end
  end

  defp decode_position(_), do: {:error, :invalid_finding_cursor}

  defp cursor_id(id) when is_integer(id) and id > 0, do: {:ok, id}
  defp cursor_id(id), do: Ecto.UUID.cast(id)

  defp fingerprint(binding) do
    digest = :crypto.hash(:sha256, :erlang.term_to_binary(binding, [:deterministic]))
    Base.url_encode64(digest, padding: false)
  end
end
