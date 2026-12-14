defmodule GroupherServer.Observer.Findings.Cursor do
  @moduledoc """
  将游标绑定到已授权范围、排序和筛选条件。

      Authorized query binding -> cursor -> stable page position
  """

  @doc "生成内部查询位置的不透明表示。"
  def encode(binding, position, time, id) do
    [fingerprint(binding), position, DateTime.to_unix(time, :microsecond), id]
    |> Jason.encode!()
    |> Base.url_encode64(padding: false)
  end

  @doc "验证游标归属，并恢复 UTC 时间及公开标识。"
  def decode(_binding, nil), do: {:ok, nil}

  def decode(binding, cursor) when is_binary(cursor) and byte_size(cursor) <= 512 do
    with {:ok, decoded} <- Base.url_decode64(cursor, padding: false),
         {:ok, [hash, n, timestamp, id]} <- Jason.decode(decoded),
         true <- hash == fingerprint(binding) and is_integer(n) and is_integer(timestamp),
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
