defmodule GroupherServer.Messaging.NotificationRead do
  @moduledoc """
  隔离投影的阅读确认。全分类按当前可见快照，单条按所见上界。
  来源授权及投影追平由调用方负责。

      visible snapshot -> recipient lock -> read progress -> unread delta and receipt
  """

  import Ecto.Query
  import GroupherServer.Messaging.NotificationAuthority, only: [scoped?: 1, supported?: 1]
  alias GroupherServer.{Accounts, Messaging, Repo}
  alias Accounts.Model.User
  alias Messaging.{NotificationAuthority, NotificationScan, NotificationStore}
  alias GroupherServerWeb.Endpoint

  @prefix "messaging"
  @salt "messaging.read"
  @cursor_salt "messaging.page"
  @streams ~w(notification mention)

  @doc "按当前已核准的投影读取一页。同一批取人数和所见上界，返回绑定本人及分类的游标。"
  def page(recipient, stream, limit, cursor, revision, authorize)
      when stream in @streams and limit in 1..100 and is_integer(revision) and revision > 0 and
             is_function(authorize, 1) do
    with {:ok, anchor} <- anchor(cursor, recipient, stream, revision) do
      locked(recipient, fn _ ->
        coverage = NotificationScan.coverage(recipient, stream, authorize)
        {:ok, rows} = page_rows(coverage, recipient, limit + 1, stream, anchor)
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

        with {:ok, ^revision, anchors} <-
               anchors(coverage, recipient, Enum.map(entries, & &1.id), authorize) do
          by_id = Map.new(anchors, &{&1.id, &1})

          visible =
            Enum.map(entries, fn row ->
              row
              |> Map.drop([:boundary, :notice_id])
              |> Map.put(:actor_count, Map.fetch!(by_id, row.id).actor_count)
              |> Map.put(
                :read_ref,
                verified_token(recipient, Map.fetch!(by_id, row.id), revision)
              )
            end)

          {:ok, %{entries: visible, continuation: next}}
        else
          _ -> {:error, :unavailable}
        end
      end)
    end
  end

  defp page_rows({:ok, scan}, recipient, limit, stream, anchor) do
    query =
      from(m in "messages",
        join: e in "inbox_scan_entries",
        on: e.message_id == m.id and e.scan_id == ^scan.id,
        where: m.recipient_id == ^recipient and m.stream == ^stream and m.visible and e.eligible,
        order_by: [desc: m.activity_at, desc: m.id],
        limit: ^limit,
        select: %{
          id: m.id,
          shape: m.shape,
          activity_at: m.activity_at,
          unread: m.unread,
          group_type: m.group_type,
          target_ref: m.target_ref,
          actor_count: e.actor_count
        }
      )

    query =
      case anchor do
        nil ->
          query

        {time, id} ->
          where(query, [m], m.activity_at < ^time or (m.activity_at == ^time and m.id < ^id))
      end

    {:ok, Repo.all(query, prefix: @prefix)}
  end

  defp page_rows(_, recipient, limit, stream, anchor) do
    NotificationStore.projected_rows(recipient, limit, stream, anchor)
  end

  @doc "分流核对授权及阅读边界。已完成时使用核准的扫描，缺证时按预算核实成员。"
  def checked_summary(recipient, scan_limit, authorize)
      when scan_limit in 1..500 and supported?(authorize) do
    locked(recipient, fn _ ->
      with {:ok, revision} <- verify([], authorize),
           checked = same_revision(authorize, revision),
           {:ok, mention} <-
             checked_count(recipient, "mention", scan_limit, checked),
           {:ok, notification} <-
             checked_count(recipient, "notification", scan_limit, checked),
           {:ok, ^revision} <- verify([], authorize) do
        {:ok, %{mention: mention, notification: notification}}
      else
        _ -> {:error, :unavailable}
      end
    end)
  end

  defp same_revision(authorize, revision) when scoped?(authorize) do
    fn
      :facts, ids ->
        case authorize.(:facts, ids) do
          {:ok, ^revision, visible, versions} -> {:ok, revision, visible, versions}
          _ -> {:error, :unavailable}
        end

      :versions, versions ->
        authorize.(:versions, versions)
    end
  end

  defp same_revision(authorize, revision) do
    fn ids ->
      case authorize.(ids) do
        {:ok, ^revision, %MapSet{} = visible} -> {:ok, revision, visible}
        _ -> {:error, :unavailable}
      end
    end
  end

  defp checked_count(recipient, stream, limit, authorize) do
    case NotificationScan.coverage(recipient, stream, authorize) do
      {:ok, %{full_coverage: true} = scan} -> count_covered_unread(scan, authorize, limit)
      _ -> direct_count(recipient, stream, limit, authorize)
    end
  end

  defp direct_count(recipient, stream, limit, authorize) do
    # 另一分类为空时，只验证该分类，不连接所有已授权成员。
    present = from(m in "messages", where: m.recipient_id == ^recipient and m.stream == ^stream)

    if Repo.exists?(present, prefix: @prefix) do
      count_members(recipient, stream, limit, authorize)
    else
      with {:ok, _} <- verify([], authorize), do: {:ok, 0}
    end
  end

  defp count_members(recipient, stream, limit, authorize) do
    query =
      from(member in "message_members",
        join: message in "messages",
        on: message.id == member.message_id,
        join: n in "notice_facts",
        on: n.id == member.notice_id,
        where: member.recipient_id == ^recipient and member.active and is_nil(n.withdrawn_at),
        where: message.stream == ^stream,
        where:
          (message.shape == "single" and is_nil(message.read_at)) or
            (message.shape == "group" and member.generation > message.read_through),
        limit: ^(limit + 1),
        select: %{id: member.message_id, notice_id: member.notice_id}
      )

    rows = Repo.all(query, prefix: @prefix)
    ids = Enum.map(rows, & &1.notice_id)

    with true <- length(rows) <= limit,
         {:ok, _, %MapSet{} = visible, _} <- NotificationAuthority.capture(authorize, ids) do
      count =
        rows
        |> Enum.filter(&MapSet.member?(visible, &1.notice_id))
        |> Enum.uniq_by(& &1.id)
        |> length()

      {:ok, count}
    else
      _ -> {:error, :unavailable}
    end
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

  @doc "对锁内已经核验的展示锚点签名，调用方只传服务端读取的原成员及授权修订。"
  def verified_token(recipient, row, revision, proof \\ nil) do
    reference = {recipient, row.id, row.member_id, row.notice_id, row.boundary, revision}
    reference = if is_nil(proof), do: reference, else: Tuple.insert_at(reference, 6, proof)
    Phoenix.Token.encrypt(Endpoint, @salt, reference)
  end

  @doc "签发绑定本人、原成员、事实和权限修订的引用。核验器返回当前修订和合法事实集合。"
  def reference(recipient, message_id, authorize) when supported?(authorize) do
    locked(recipient, fn _ ->
      with {:ok, revision, [anchor]} <- verified_anchors(recipient, [message_id], authorize) do
        {:ok, verified_token(recipient, anchor, revision, anchor.community_versions)}
      else
        _ -> {:error, :unavailable}
      end
    end)
  end

  @doc "锁内重验原成员与连续权限，按所见上界确认。未知证据或原锚点失效时拒绝。"
  def confirm(recipient, reference, authorize)
      when is_binary(reference) and supported?(authorize) do
    case Phoenix.Token.decrypt(Endpoint, @salt, reference) do
      {:ok, {^recipient, _, _, _, _, _} = anchor} ->
        confirm_anchor(Tuple.insert_at(anchor, 6, nil), authorize)

      {:ok, {^recipient, _, _, _, _, _, proof} = anchor} when is_map(proof) ->
        confirm_anchor(anchor, authorize)

      _ ->
        {:error, :invalid_reference}
    end
  end

  defp confirm_anchor({recipient, id, member_id, notice_id, boundary, revision, proof}, authorize) do
    locked(recipient, fn now ->
      with {:ok, :current} <- NotificationAuthority.validate(authorize, proof),
           {:ok, ^revision, [%{community_versions: ^proof}]} <-
             verified_anchors(recipient, [id], authorize),
           true <- valid_anchor?(recipient, id, member_id, notice_id, boundary),
           row when not is_nil(row) <- current_message(recipient, id) do
        advance(recipient, row, boundary, now)
      else
        _ -> {:error, :unavailable}
      end
    end)
  end

  defp current_message(recipient, id) do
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

    Repo.one(query, prefix: @prefix)
  end

  defp valid_anchor?(recipient, id, member_id, notice_id, boundary) do
    query =
      from(member in "message_members",
        join: n in "notice_facts",
        on: n.id == member.notice_id,
        where:
          member.recipient_id == ^recipient and member.id == ^member_id and
            member.notice_id == ^notice_id and
            member.message_id == ^id and member.active and member.visible and
            is_nil(n.withdrawn_at)
      )

    query =
      if is_nil(boundary),
        do: where(query, [m], is_nil(m.generation)),
        else: where(query, [m], m.generation == ^boundary)

    Repo.exists?(query, prefix: @prefix)
  end

  defp verified_anchors(recipient, [id] = ids, authorize) do
    case current_message(recipient, id) do
      nil ->
        {:error, :unavailable}

      row ->
        anchors(
          NotificationScan.coverage(recipient, row.stream, authorize),
          recipient,
          ids,
          authorize
        )
    end
  end

  defp anchors({:ok, scan}, recipient, ids, authorize) do
    query =
      from(e in "inbox_scan_entries",
        where:
          e.scan_id == ^scan.id and e.recipient_id == ^recipient and e.message_id in ^ids and
            e.eligible and e.full_coverage,
        join: m in "messages",
        on: m.id == e.message_id,
        select: %{
          actor_count: fragment("CASE WHEN ? = 'group' THEN ? END", m.shape, e.actor_count),
          id: e.message_id,
          notice_id: e.notice_id,
          member_id: e.member_id,
          boundary: e.boundary
        }
      )

    rows = Repo.all(query, prefix: @prefix)

    with true <- length(rows) == length(ids),
         {:ok, revision, by_notice} <- verify_with_proof(rows, authorize),
         true <- revision == scan.revision do
      {:ok, revision, put_community_versions(rows, by_notice)}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp anchors(_, recipient, ids, authorize) do
    query =
      from(member in "message_members",
        join: m in "messages",
        on: m.id == member.message_id,
        join: n in "notice_facts",
        on: n.id == member.notice_id,
        where:
          member.recipient_id == ^recipient and member.message_id in ^ids and member.active and
            member.visible and m.visible and is_nil(n.withdrawn_at),
        limit: 501,
        order_by: [asc: member.message_id, desc: member.generation],
        select: %{
          id: member.message_id,
          actor_id: member.actor_id,
          include: m.shape == "group" and (not m.unread or member.generation > m.read_through),
          shape: m.shape,
          notice_id: n.id,
          member_id: member.id,
          boundary: member.generation
        }
      )

    rows = Repo.all(query, prefix: @prefix)

    anchors =
      rows
      |> Enum.group_by(& &1.id)
      |> Enum.map(fn {_, members} ->
        first = hd(members)

        actors =
          for row <- members,
              row.include,
              not is_nil(row.actor_id),
              into: MapSet.new(),
              do: row.actor_id

        Map.put(first, :actor_count, if(first.shape == "group", do: MapSet.size(actors)))
      end)

    with true <- length(rows) <= 500 and length(anchors) == length(ids),
         {:ok, revision, by_notice} <- verify_with_proof(rows, authorize) do
      {:ok, revision, put_community_versions(anchors, by_notice)}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp put_community_versions(rows, by_notice) do
    Enum.map(rows, &Map.put(&1, :community_versions, Map.get(by_notice, &1.notice_id)))
  end

  defp verify_with_proof(rows, authorize) do
    case verify_visibility_with_proof(rows, authorize) do
      {:error, :stale_scan} -> {:error, :unavailable}
      result -> result
    end
  end

  defp verify(rows, authorize) do
    case verify_visibility(rows, authorize) do
      {:error, :stale_scan} -> {:error, :unavailable}
      result -> result
    end
  end

  defp verify_visibility(rows, authorize) do
    with {:ok, revision, _} <- verify_visibility_with_proof(rows, authorize) do
      {:ok, revision}
    end
  end

  defp verify_visibility_with_proof(rows, authorize) do
    ids = Enum.map(rows, & &1.notice_id)

    case NotificationAuthority.capture(authorize, ids) do
      {:ok, revision, %MapSet{} = visible, by_notice}
      when is_integer(revision) and revision > 0 ->
        requested = MapSet.new(ids)

        cond do
          requested == visible -> {:ok, revision, by_notice}
          MapSet.subset?(visible, requested) -> {:error, :stale_scan}
          true -> {:error, :unavailable}
        end

      _ ->
        {:error, :unavailable}
    end
  end

  @doc "按分类和操作编号确认当前可见未读，重放返回原计数及部分完成终态。"
  def all(recipient, stream, operation, authorize)
      when stream in @streams and supported?(authorize) do
    with {:ok, ^operation} <- Ecto.UUID.cast(operation),
         {:ok, operation} <- Ecto.UUID.dump(operation) do
      locked(recipient, fn now ->
        query =
          from(r in "read_receipts",
            where: r.recipient_id == ^recipient and r.operation_ref == ^operation,
            select: %{
              stream: r.stream,
              count: r.affected_count,
              interrupted: r.interrupted,
              scan_id: r.scan_id,
              after_id: r.after_message_id
            }
          )

        case Repo.one(query, prefix: @prefix) do
          nil ->
            case NotificationScan.coverage(recipient, stream, authorize) do
              {:ok, %{full_coverage: true} = scan} ->
                case read_batch(scan, operation, 0, 0, authorize, now) do
                  {:error, :stale_scan} -> {:error, :unavailable}
                  result -> result
                end

              _ ->
                with {:ok, _} <- verify_unread(recipient, stream, authorize) do
                  mark_all(recipient, stream, operation, now, nil, nil, 0, nil)
                end
            end

          %{stream: ^stream, interrupted: true, count: count} ->
            partial(count)

          %{stream: ^stream, scan_id: nil, count: count} ->
            {:ok, count}

          %{stream: ^stream, scan_id: id, after_id: after_id, count: count} ->
            result =
              with {:ok, scan} <- NotificationScan.resume_read(recipient, stream, id, authorize) do
                read_batch(scan, operation, after_id, count, authorize, now)
              end

            case result do
              {:error, :stale_scan} ->
                interrupt_scan(recipient, stream, id, now)
                partial(count)

              result ->
                result
            end

          _ ->
            {:error, :operation_conflict}
        end
      end)
    else
      _ -> {:error, :invalid_operation}
    end
  end

  @doc "在收件人锁内终止失效扫描的待续收据，保留已提交计数和防重键。"
  def interrupt_scan(recipient, stream, scan_id, now) do
    query =
      from(r in "read_receipts",
        where: r.recipient_id == ^recipient and r.stream == ^stream and r.scan_id == ^scan_id
      )

    Repo.update_all(
      query,
      [
        set: [
          scan_id: nil,
          after_message_id: nil,
          interrupted: true,
          completed_at: now,
          updated_at: now
        ]
      ],
      prefix: @prefix
    )
  end

  defp partial(count), do: {:ok, %{state: :partial, affected_count: count}}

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
    NotificationScan.invalidate(recipient, now)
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
    NotificationScan.invalidate(recipient, now)

    remaining =
      from(member in "message_members",
        where: member.message_id == ^row.id and member.active and member.generation > ^boundary
      )

    open = boundary < row.latest and Repo.exists?(remaining, prefix: @prefix)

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

  defp count_covered_unread(scan, authorize, limit) do
    unread =
      from(e in "inbox_scan_entries",
        where: e.scan_id == ^scan.id and e.eligible and e.unread
      )

    sample =
      from(e in unread, order_by: e.message_id, limit: ^limit, select: %{notice_id: e.notice_id})

    rows = Repo.all(sample, prefix: @prefix)

    with {:ok, revision} <- verify(rows, authorize),
         true <- revision == scan.revision do
      count =
        if length(rows) < limit do
          length(rows)
        else
          Repo.aggregate(unread, :count, prefix: @prefix)
        end

      {:ok, count}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp read_batch(scan, operation, after_id, count, authorize, now) do
    query =
      from(e in "inbox_scan_entries",
        where: e.scan_id == ^scan.id and e.eligible and e.unread and e.message_id > ^after_id,
        order_by: e.message_id,
        limit: 501,
        select: %{id: e.message_id, notice_id: e.notice_id}
      )

    {rows, tail} = Repo.all(query, prefix: @prefix) |> Enum.split(500)

    with {:ok, revision, by_notice} <- verify_visibility_with_proof(rows, authorize),
         true <- revision == scan.revision,
         {:ok, versions} <- NotificationAuthority.merge_all(scan.community_versions, by_notice),
         true <- versions == scan.community_versions do
      next = if tail != [], do: List.last(rows).id

      mark_all(
        scan.recipient_id,
        scan.stream,
        operation,
        now,
        scan,
        Enum.map(rows, & &1.id),
        count,
        next
      )
    else
      false -> {:error, :stale_scan}
      error -> error
    end
  end

  defp verify_unread(recipient, stream, authorize) do
    query =
      from(member in "message_members",
        join: m in "messages",
        on: m.id == member.message_id,
        where:
          member.recipient_id == ^recipient and m.stream == ^stream and m.unread and member.active and
            member.visible,
        where: m.shape == "single" or member.generation > m.read_through,
        select: %{notice_id: member.notice_id},
        limit: 501
      )

    rows = Repo.all(query, prefix: @prefix)
    if length(rows) > 500, do: {:error, :unavailable}, else: verify(rows, authorize)
  end

  defp bounds(target, scan) when not is_nil(scan) do
    tail =
      from(member in "message_members",
        where: member.message_id == parent_as(:target).id and member.active,
        order_by: [desc: member.generation],
        limit: 1,
        select: %{generation: member.generation, visible: member.visible}
      )

    from(m in target,
      as: :target,
      join: e in "inbox_scan_entries",
      on: e.message_id == m.id and e.scan_id == ^scan.id,
      inner_lateral_join: last in subquery(tail),
      on: true,
      where: m.shape == "group" and e.unread,
      select: %{
        id: m.id,
        boundary: e.boundary,
        last: last.generation,
        unread: last.generation > e.boundary and last.visible
      }
    )
  end

  defp bounds(target, nil) do
    from(m in target,
      join: member in "message_members",
      on: member.message_id == m.id,
      where: m.shape == "group" and member.active and member.generation > m.read_through,
      group_by: m.id,
      select: %{
        id: m.id,
        boundary: max(member.generation) |> filter(member.visible),
        last: max(member.generation),
        unread: false
      }
    )
  end

  defp mark_all(recipient, stream, operation, now, scan, ids, previous, next) do
    target =
      from(m in "messages",
        where: m.recipient_id == ^recipient and m.stream == ^stream and m.visible and m.unread
      )

    target = if ids, do: where(target, [m], m.id in ^ids), else: target

    {singles, _} =
      Repo.update_all(
        from(m in target, where: m.shape == "single"),
        [set: [read_at: now, unread: false, updated_at: now], inc: [revision: 1]],
        prefix: @prefix
      )

    bounds = bounds(target, scan)

    query =
      from(m in "messages",
        join: b in subquery(bounds),
        on: b.id == m.id,
        where: not is_nil(b.boundary),
        update: [
          set: [
            read_through: b.boundary,
            unread: b.unread,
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

    {groups, remaining} = Repo.update_all(select(query, [m], m.unread), [], prefix: @prefix)
    changed = singles + groups
    if ids && changed != length(ids), do: Repo.rollback(:unavailable)
    cleared = singles + Enum.count(remaining, &(!&1))

    if changed > 0 do
      NotificationScan.invalidate(recipient, now)
      if cleared > 0, do: decrement(recipient, stream, cleared, now)
    end

    count = previous + changed

    row = %{
      recipient_id: recipient,
      stream: stream,
      operation_ref: operation,
      affected_count: count,
      scan_id: if(next, do: scan.id),
      after_message_id: next,
      completed_at: if(is_nil(next), do: now),
      inserted_at: now,
      updated_at: now
    }

    Repo.insert_all("read_receipts", [row],
      prefix: @prefix,
      conflict_target: [:recipient_id, :operation_ref],
      on_conflict:
        {:replace, [:affected_count, :scan_id, :after_message_id, :completed_at, :updated_at]}
    )

    if next do
      NotificationScan.keep_reading(scan, now)
      {:ok, %{state: :pending, affected_count: count}}
    else
      {:ok, count}
    end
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
