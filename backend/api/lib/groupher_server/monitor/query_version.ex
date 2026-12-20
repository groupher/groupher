defmodule GroupherServer.Monitor.QueryVersion do
  @moduledoc """
  对已授权的轻量投影计算集合版本，避免把完整证据文档带入列表校验。

      已授权选集 -> 影响读取的字段投影 -> 计数与双种子版本
  """
  import Ecto.Query
  alias GroupherServer.Repo

  def read(query, fields) do
    rows = select(query, [r], map(r, ^fields))

    value =
      Repo.one(
        from(r in subquery(rows),
          select: %{
            total: count(),
            first_hash:
              fragment("COALESCE(sum(hash_record_extended(?, 0)::numeric), 0)::text", r),
            second_hash:
              fragment("COALESCE(sum(hash_record_extended(?, 1)::numeric), 0)::text", r)
          }
        )
      )

    version =
      :crypto.hash(:sha256, :erlang.term_to_binary(value, [:deterministic]))
      |> Base.url_encode64(padding: false)

    {:ok, %{total: value.total, version: version}}
  end
end
