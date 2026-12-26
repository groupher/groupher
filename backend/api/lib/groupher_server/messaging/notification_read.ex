defmodule GroupherServer.Messaging.NotificationRead do
  @moduledoc """
  隔离投影的阅读确认。全分类按当前可见快照，单条按所见上界。
  来源授权及投影追平由调用方负责。

      visible snapshot -> recipient lock -> read progress -> unread delta and receipt
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, Messaging, Repo}
  alias Accounts.Model.User
  alias Messaging.NotificationStore
  alias GroupherServerWeb.Endpoint

  @prefix "messaging"
  @salt "messaging.read"
  @cursor_salt "messaging.page"
  @streams ~w(notification mention)

  @doc "按当前已核准的投影读取一页。同一批取人数和所见上界，返回绑定本人及分类的游标。"
  def page(recipient, stream, limit, cursor, revision)
      when stream in @streams and limit in 1..100 and is_integer(revision) and revision > 0 do
    with {:ok, anchor} <- anchor(cursor, recipient, stream, revision) do
      locked(recipient, fn _ ->
        {:ok, rows} = NotificationStore.projected_page(recipient, limit + 1, stream, anchor)
        {entries, rest} = Enum.split(rows, limit)

        next =
          if rest != [] do
            row = List.last(entries)

            Phoenix.Token.encrypt(
              Endpoint,
              @cursor_salt,
              {recipient, stream, revision, row.activity_at, row.id}
            )
          end

        visible =
          Enum.map(entries, fn row ->
            row
            |> Map.drop([:boundary, :notice_id])
            |> Map.put(:read_ref, token(recipient, row.id, row.boundary))
          end)

        {:ok, %{entries: visible, continuation: next}}
      end)
    end
  end

  @doc "投影滞后时在预算内核实实际未读事实。预算不足时拒绝返回部分计数。"
  def checked_summary(recipient, scan_limit, authorize)
      when scan_limit in 1..500 and is_function(authorize, 1) do
    query =
      from(member in "message_members",
        join: message in "messages",
        on: message.id == member.message_id,
        join: n in "notice_facts",
        on: n.id == member.notice_id,
        where: member.recipient_id == ^recipient and member.active and is_nil(n.withdrawn_at),
        where:
          (message.shape == "single" and is_nil(message.read_at)) or
            (message.shape == "group" and member.generation > message.read_through),
        limit: ^(scan_limit + 1),
        select: %{id: member.message_id, notice_id: member.notice_id, stream: message.stream}
      )

    locked(recipient, fn _ ->
      rows = Repo.all(query, prefix: @prefix)

      with true <- length(rows) <= scan_limit,
           {:ok, %MapSet{} = visible} <- authorize.(Enum.map(rows, & &1.notice_id)) do
        counts =
          rows
          |> Enum.filter(&MapSet.member?(visible, &1.notice_id))
          |> Enum.uniq_by(& &1.id)
          |> Enum.frequencies_by(& &1.stream)

        {:ok,
         %{
           mention: Map.get(counts, "mention", 0),
           notification: Map.get(counts, "notification", 0)
         }}
      else
        _ -> {:error, :unavailable}
      end
    end)
  end

  @doc "按收件人汇总两类可见未读展示数。调用方须先核实投影覆盖当前授权。"
  def summary(recipient) do
    query =
      from(s in "unread_summaries",
        where: s.recipient_id == ^recipient,
        select: {s.stream, s.visible_unread_count}
      )

    counts = Map.new(Repo.all(query, prefix: @prefix))

    {:ok,
     %{mention: Map.get(counts, "mention", 0), notification: Map.get(counts, "notification", 0)}}
  end

  defp anchor(nil, _, _, _), do: {:ok, nil}

  defp anchor(cursor, recipient, stream, revision) when is_binary(cursor) do
    case Phoenix.Token.decrypt(Endpoint, @cursor_salt, cursor) do
      {:ok, {^recipient, ^stream, ^revision, time, id}} -> {:ok, {time, id}}
      _ -> {:error, :invalid_cursor}
    end
  end

  defp token(recipient, id, boundary) do
    Phoenix.Token.encrypt(Endpoint, @salt, {recipient, id, boundary})
  end

  @doc "返回绑定收件人和展示的不可见代次引用。"
  def reference(recipient, message_id) do
    query =
      from(m in "messages",
        join: member in "message_members",
        on: member.message_id == m.id,
        where:
          m.recipient_id == ^recipient and m.id == ^message_id and m.visible and member.active and
            member.visible,
        group_by: m.id,
        select: {m.id, max(member.generation)}
      )

    case Repo.one(query, prefix: @prefix) do
      nil -> {:error, :unavailable}
      {id, boundary} -> {:ok, token(recipient, id, boundary)}
    end
  end

  @doc "按所见上界确认一条，延迟到达的旧确认不能覆盖后续成员。"
  def confirm(recipient, reference) when is_binary(reference) do
    case Phoenix.Token.decrypt(Endpoint, @salt, reference) do
      {:ok, {^recipient, id, boundary}} ->
        locked(recipient, fn now ->
          query =
            from(m in "messages",
              where: m.recipient_id == ^recipient and m.id == ^id and m.visible,
              select: %{
                id: m.id,
                stream: m.stream,
                unread: m.unread,
                through: m.read_through,
                latest: m.latest_generation,
                read_at: m.read_at
              }
            )

          case Repo.one(query, prefix: @prefix) do
            nil -> {:error, :unavailable}
            row -> advance(recipient, row, boundary, now)
          end
        end)

      _ ->
        {:error, :invalid_reference}
    end
  end

  @doc "按分类和操作编号确认当前可见未读，重放返回原计数。"
  def all(recipient, stream, operation) when stream in @streams do
    with {:ok, ^operation} <- Ecto.UUID.cast(operation),
         {:ok, operation} <- Ecto.UUID.dump(operation) do
      locked(recipient, fn now ->
        query =
          from(r in "read_receipts",
            where: r.recipient_id == ^recipient and r.operation_ref == ^operation,
            select: {r.stream, r.affected_count}
          )

        case Repo.one(query, prefix: @prefix) do
          nil -> mark_all(recipient, stream, operation, now)
          {^stream, count} -> {:ok, count}
          _ -> {:error, :operation_conflict}
        end
      end)
    else
      _ -> {:error, :invalid_operation}
    end
  end

  defp locked(recipient, operation) do
    Repo.transact_result(fn ->
      case Repo.one(
             from(u in User, where: u.id == ^recipient, select: u.id, lock: "FOR NO KEY UPDATE")
           ) do
        nil -> {:error, :unavailable}
        _ -> operation.(DateTime.utc_now())
      end
    end)
  end

  defp advance(_, %{read_at: read_at}, nil, _) when not is_nil(read_at), do: {:ok, 0}

  defp advance(recipient, %{latest: nil} = row, nil, now) do
    change(row.id, read_at: now, unread: false, updated_at: now)
    decrement(recipient, row.stream, 1, now)
    {:ok, 1}
  end

  defp advance(_, %{through: through}, boundary, _)
       when is_integer(boundary) and boundary <= through do
    {:ok, 0}
  end

  defp advance(recipient, row, boundary, now)
       when is_integer(boundary) and boundary <= row.latest do
    remaining =
      from(member in "message_members",
        where: member.message_id == ^row.id and member.active and member.generation > ^boundary
      )

    open = Repo.exists?(remaining, prefix: @prefix)

    unread =
      open and Repo.exists?(from(member in remaining, where: member.visible), prefix: @prefix)

    change(row.id,
      read_through: boundary,
      unread: unread,
      closed_at: if(!open, do: now),
      updated_at: now
    )

    if row.unread and not unread, do: decrement(recipient, row.stream, 1, now)
    {:ok, 1}
  end

  defp advance(_, _, _, _), do: {:error, :invalid_reference}

  defp change(id, fields) do
    {1, _} =
      Repo.update_all(
        from(m in "messages", where: m.id == ^id),
        [set: fields, inc: [revision: 1]],
        prefix: @prefix
      )
  end

  defp mark_all(recipient, stream, operation, now) do
    target =
      from(m in "messages",
        where: m.recipient_id == ^recipient and m.stream == ^stream and m.visible and m.unread
      )

    {singles, _} =
      Repo.update_all(
        from(m in target, where: m.shape == "single"),
        [set: [read_at: now, unread: false, updated_at: now], inc: [revision: 1]],
        prefix: @prefix
      )

    bounds =
      from(m in target,
        join: member in "message_members",
        on: member.message_id == m.id,
        where: m.shape == "group" and member.active and member.generation > m.read_through,
        group_by: m.id,
        select: %{
          id: m.id,
          boundary: max(member.generation) |> filter(member.visible),
          last: max(member.generation)
        }
      )

    query =
      from(m in "messages",
        join: b in subquery(bounds),
        on: b.id == m.id,
        where: not is_nil(b.boundary),
        update: [
          set: [
            read_through: b.boundary,
            unread: false,
            updated_at: ^now,
            closed_at:
              fragment(
                "CASE WHEN ? = ? THEN ? ELSE NULL END",
                b.boundary,
                b.last,
                type(^now, :utc_datetime_usec)
              )
          ],
          inc: [revision: 1]
        ]
      )

    {groups, _} = Repo.update_all(query, [], prefix: @prefix)
    count = singles + groups
    if count > 0, do: decrement(recipient, stream, count, now)

    Repo.insert_all(
      "read_receipts",
      [
        %{
          recipient_id: recipient,
          stream: stream,
          operation_ref: operation,
          affected_count: count,
          completed_at: now,
          inserted_at: now,
          updated_at: now
        }
      ],
      prefix: @prefix
    )

    {:ok, count}
  end

  defp decrement(recipient, stream, count, now) do
    query =
      from(s in "unread_summaries", where: s.recipient_id == ^recipient and s.stream == ^stream)

    {1, _} =
      Repo.update_all(
        query,
        [set: [updated_at: now], inc: [visible_unread_count: -count, revision: 1]],
        prefix: @prefix
      )
  end
end
