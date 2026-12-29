defmodule GroupherServer.Monitor.API.Snapshot do
  @moduledoc """
  固定 API 分页的完成可见边界和实际记录集合，变化时明确失效。

      查询绑定 -> 签名快照 / 游标 -> 集合版本复核

  集合摘要与完整计数共用一次聚合，不保存查询历史或把迟提交混入旧页。
  """
  import Ecto.Query
  alias GroupherServer.Repo
  alias Helper.ORM.Pagi.CursorCodec

  @surface "monitor:api:records"
  @order %{"fields" => ["primary", "time", "id"]}
  @lifetime 900

  @doc "恢复签名边界和位置；新查询由服务端创建边界。"
  def open(_binding, nil) do
    now = DateTime.utc_now()

    {:ok,
     %{
       visible_until: now,
       retained_after: DateTime.add(now, -30, :day),
       version: nil,
       position: nil
     }}
  end

  def open(binding, token) do
    with {:ok, %{cursor: payload}} <-
           CursorCodec.decode(token,
             surface: @surface,
             order: @order,
             fingerprint: fingerprint(binding)
           ),
         {:ok, %{"visible" => visible, "retained" => retained, "version" => version} = data} <-
           Jason.decode(payload),
         {:ok, visible} <- DateTime.from_unix(visible, :microsecond),
         {:ok, retained} <- DateTime.from_unix(retained, :microsecond),
         age = DateTime.diff(DateTime.utc_now(), visible),
         true <- age >= 0 and age <= @lifetime and is_binary(version),
         {:ok, position} <- position(data["position"]) do
      {:ok,
       %{visible_until: visible, retained_after: retained, version: version, position: position}}
    else
      _ -> {:error, :invalid_api_snapshot}
    end
  end

  @doc "计数与稳定身份摘要使用同一范围；不在响应返回任何隐藏身份。"
  def version(query) do
    %{total: total, first_hash: first, second_hash: second} = Repo.one(version_query(query))
    %{total: total, version: fingerprint({total, first, second})}
  end

  @doc "返回同一版本聚合，供受控 SQL 计划验收使用。非安全边界，授权与签名另行校验。"
  def version_query(query) do
    select(query, [row], %{
      total: count(row.id),
      first_hash: fragment("COALESCE(sum(hash_record_extended(?, 0)::numeric), 0)::text", row),
      second_hash: fragment("COALESCE(sum(hash_record_extended(?, 1)::numeric), 0)::text", row)
    })
  end

  @doc "在读页前后复核，迟提交、补写和清理均不能静默改变集合。"
  def unchanged(nil, _), do: {:ok, :pass}
  def unchanged(version, version), do: {:ok, :pass}
  def unchanged(_, _), do: {:error, :api_snapshot_changed}

  @doc "将边界、集合摘要和可选位置共同签名。"
  def encode(binding, snapshot, position \\ nil) do
    payload = %{
      visible: DateTime.to_unix(snapshot.visible_until, :microsecond),
      retained: DateTime.to_unix(snapshot.retained_after, :microsecond),
      version: snapshot.version,
      position: position
    }

    CursorCodec.encode(%{
      cursor: Jason.encode!(payload),
      surface: @surface,
      order: @order,
      fingerprint: fingerprint(binding)
    })
  end

  defp position(nil), do: {:ok, nil}

  defp position([primary, at, id])
       when (is_integer(primary) or is_nil(primary)) and is_integer(at) do
    with {:ok, at} <- DateTime.from_unix(at, :microsecond),
         {:ok, id} <- identity(id) do
      {:ok, {primary, at, id}}
    end
  end

  defp position(_), do: {:error, :invalid_api_cursor}
  defp identity(id) when is_integer(id) and id > 0, do: {:ok, id}
  defp identity(id), do: Ecto.UUID.cast(id)

  defp fingerprint(binding) do
    :crypto.hash(:sha256, :erlang.term_to_binary(binding, [:deterministic]))
    |> Base.url_encode64(padding: false)
  end
end
