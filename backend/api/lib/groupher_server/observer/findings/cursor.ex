defmodule GroupherServer.Observer.Findings.Cursor do
  @moduledoc """
  将游标绑定到已授权范围、排序和筛选条件。

      Authorized query binding -> cursor -> stable page position
  """

  alias Helper.ORM.Pagi.CursorCodec

  @surface "observer:findings"
  @order %{"fields" => ["position", "time", "id"]}

  @doc "为查询尾项生成已签名的游标。空页没有游标。"
  def encode(_, nil), do: {:ok, nil}

  def encode(binding, {position, time, id}) do
    CursorCodec.encode(%{
      cursor: Jason.encode!([position, DateTime.to_unix(time, :microsecond), id]),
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
         {:ok, [n, timestamp, id]} <- Jason.decode(payload),
         true <- is_integer(n) and is_integer(timestamp),
         {:ok, time} <- DateTime.from_unix(timestamp, :microsecond),
         {:ok, id} <- Ecto.UUID.cast(id) do
      {:ok, {n, time, id}}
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
       finding.recurrence_until, finding.recurrence_ingested_before}
    )
  end

  defp fingerprint(binding) do
    digest = :crypto.hash(:sha256, :erlang.term_to_binary(binding, [:deterministic]))
    Base.url_encode64(digest, padding: false)
  end
end
