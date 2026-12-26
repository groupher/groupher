defmodule GroupherServer.Messaging.NotificationScan do
  @moduledoc """
  失效投影的隔离对照。按源活动顺序有界读取，逐批向当前授权方核实事实。
  仅返回当前合法的展示定位与排序时间。每次续查须提供相同授权修订。

      active members -> current access batch -> latest visible activity -> opaque continuation
  """

  import Ecto.Query
  alias GroupherServer.Repo
  alias GroupherServerWeb.Endpoint

  @prefix "messaging"
  @salt "messaging.visible-scan"

  @doc "每次最多检查 scan_limit 条活动。未完成时用 continuation 继续，权限修订变化须重新开始。"
  def page(recipient, stream, revision, limit, scan_limit, continuation, authorize)
      when stream in ["notification", "mention"] and is_integer(revision) and revision > 0 and
             limit in 1..100 and scan_limit in 1..500 and is_function(authorize, 1) do
    with {:ok, state} <- resume(continuation, recipient, stream, revision),
         rows <- candidates(recipient, stream, state.after, scan_limit),
         {:ok, %MapSet{} = visible} <- authorize.(Enum.map(rows, & &1.notice_id)) do
      result = select(rows, state, visible, limit)
      complete = length(rows) < scan_limit and result.consumed == length(rows)
      next = if complete, do: nil, else: cursor(recipient, stream, revision, result)
      {:ok, %{entries: Enum.reverse(result.entries), complete: complete, continuation: next}}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp resume(nil, _, _, _), do: {:ok, %{after: nil, seen: MapSet.new()}}

  defp resume(token, recipient, stream, revision) when is_binary(token) do
    case Phoenix.Token.decrypt(Endpoint, @salt, token) do
      {:ok, {^recipient, ^stream, ^revision, anchor, seen}} -> {:ok, %{after: anchor, seen: seen}}
      _ -> {:error, :invalid_cursor}
    end
  end

  defp cursor(recipient, stream, revision, result) do
    Phoenix.Token.encrypt(
      Endpoint,
      @salt,
      {recipient, stream, revision, result.after, result.seen}
    )
  end

  defp candidates(recipient, stream, anchor, scan_limit) do
    query =
      from(member in "message_members",
        join: message in "messages",
        on: message.id == member.message_id,
        join: n in "notice_facts",
        on: n.id == member.notice_id,
        where:
          member.recipient_id == ^recipient and member.active and is_nil(n.withdrawn_at) and
            message.stream == ^stream,
        order_by: [desc: member.occurred_at, desc: member.message_id, desc: member.notice_id],
        select: %{
          id: member.message_id,
          notice_id: member.notice_id,
          activity_at: member.occurred_at
        },
        limit: ^scan_limit
      )

    Repo.all(after_anchor(query, anchor), prefix: @prefix)
  end

  defp after_anchor(query, nil), do: query

  defp after_anchor(query, {time, message, notice}) do
    from(member in query,
      where:
        member.occurred_at < ^time or
          (member.occurred_at == ^time and member.message_id < ^message) or
          (member.occurred_at == ^time and member.message_id == ^message and
             member.notice_id < ^notice)
    )
  end

  defp select(rows, state, visible, limit) do
    Enum.reduce_while(rows, Map.merge(state, %{entries: [], consumed: 0}), fn row, acc ->
      next = %{acc | after: {row.activity_at, row.id, row.notice_id}, consumed: acc.consumed + 1}

      if MapSet.member?(visible, row.notice_id) and not MapSet.member?(acc.seen, row.id) do
        entry = Map.take(row, [:id, :activity_at])
        result = %{next | entries: [entry | acc.entries], seen: MapSet.put(acc.seen, row.id)}
        if length(result.entries) == limit, do: {:halt, result}, else: {:cont, result}
      else
        {:cont, next}
      end
    end)
  end
end
