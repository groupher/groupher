defmodule GroupherServer.Messaging.NotificationScan do
  @moduledoc """
  投影失效时按固定成员水位有界归约。游标指向服务端工作和最终排序锚点。
  持续新增留在下一轮；撤销、换流、阅读和权限变化使旧工作失效。

      source watermark -> verified batches -> one row per message -> keyset page
  """

  import Ecto.Query
  import GroupherServer.Messaging.NotificationAuthority, only: [supported?: 1]
  alias GroupherServer.{Accounts, Messaging, Repo}
  alias Accounts.Model.User
  alias Messaging.{NotificationAuthority, NotificationRead}
  alias GroupherServerWeb.Endpoint

  @prefix "messaging"
  @salt "messaging.visible-scan"
  @invalid_limit 2
  @ttl_seconds 900

  @doc """
  当前授权回调须返回实际修订和本批合法事实集合，未知授权拒绝推进。
  首次扫描遇到背压时独立回收一批，释放工作后最多重试一次。
  """
  def page(recipient, stream, revision, limit, scan_limit, continuation, authorize)
      when stream in ["notification", "mention"] and is_integer(revision) and revision > 0 and
             limit in 1..100 and scan_limit in 1..500 and supported?(authorize) do
    read = fn ->
      fetch_page(recipient, stream, revision, limit, scan_limit, continuation, authorize)
    end

    case read.() do
      {:error, :backpressure} ->
        # 首次事务已回滚。独立提交回收进度，避免下一次请求再次处理同一批。
        case cleanup(recipient, stream, scan_limit) do
          {:ok, ^scan_limit} -> {:error, :backpressure}
          {:ok, _} -> read.()
          {:error, _} = error -> error
        end

      result ->
        result
    end
  end

  defp fetch_page(recipient, stream, revision, limit, scan_limit, continuation, authorize) do
    locked(recipient, fn now ->
      with {:ok, ^revision, %MapSet{} = empty, _} <- NotificationAuthority.capture(authorize, []),
           true <- MapSet.size(empty) == 0,
           {:ok, scan, anchor} <-
             start_or_resume(recipient, stream, revision, continuation, authorize, now),
           {:ok, scan} <- build(scan, scan_limit, authorize, now) do
        present(scan, anchor, limit, authorize)
      else
        {:error, :backpressure} = error -> error
        _ -> {:error, :unavailable}
      end
    end)
  end

  @doc "在收件人锁内推进事实修订。单纯追加由冻结的成员上界隔离。"
  def invalidate(recipient, now) do
    invalidate_locked([recipient], now, %{}, revision: 1)
  end

  @doc "在调用方已按账号 ID 升序取得收件人锁的事务中，批量推进授权修订。"
  def invalidate_access_in_transaction(recipients, now) when is_list(recipients) do
    if Repo.in_transaction?() do
      invalidate_locked(
        Enum.sort(Enum.uniq(recipients)),
        now,
        %{access_revision: 2},
        revision: 1,
        access_revision: 1
      )
    else
      {:error, :transaction_required}
    end
  end

  defp invalidate_locked(recipients, now, initial, increments) do
    conflict =
      from(r in "inbox_revisions", update: [inc: ^increments, set: [updated_at: ^now]])

    rows =
      for recipient <- recipients do
        Map.merge(initial, %{recipient_id: recipient, inserted_at: now, updated_at: now})
      end

    Repo.insert_all(
      "inbox_revisions",
      rows,
      prefix: @prefix,
      conflict_target: [:recipient_id],
      on_conflict: conflict
    )

    query =
      from(s in "inbox_scans",
        where: s.recipient_id in ^recipients and s.state in ["scanning", "ready", "reading"]
      )

    Repo.update_all(query, [set: [state: "invalid", updated_at: now]], prefix: @prefix)
    {:ok, :invalidated}
  end

  defp locked(recipient, operation) do
    Repo.transact_result(fn ->
      case Repo.one(
             from(u in User, where: u.id == ^recipient, lock: "FOR NO KEY UPDATE", select: u.id)
           ) do
        nil -> {:error, :unavailable}
        _ -> operation.(DateTime.utc_now())
      end
    end)
  end

  defp source_revision(recipient) do
    query = from(r in "inbox_revisions", where: r.recipient_id == ^recipient, select: r.revision)
    Repo.one(query, prefix: @prefix) || 1
  end

  defp scan_query(recipient, stream) do
    from(s in "inbox_scans",
      where:
        s.recipient_id == ^recipient and s.stream == ^stream and
          s.state in ["scanning", "ready", "reading"],
      select: %{
        id: s.id,
        recipient_id: s.recipient_id,
        stream: s.stream,
        revision: s.access_revision,
        source_revision: s.source_revision,
        high: s.member_high_water,
        after_id: s.after_member_id,
        state: s.state,
        full_coverage: s.full_coverage,
        expires_at: s.expires_at,
        community_versions: s.community_versions
      }
    )
  end

  @doc "仅在收件人锁内使用。授权回调须在同一事务内证明当前完整修订。"
  def coverage(recipient, stream, authorize) do
    with %{state: "ready"} = scan <-
           Repo.one(scan_query(recipient, stream), prefix: @prefix),
         {:ok, revision, %MapSet{} = empty, _} <- NotificationAuthority.capture(authorize, []),
         true <- MapSet.size(empty) == 0,
         true <- fresh?(scan, revision, source_revision(recipient), DateTime.utc_now()),
         true <- scan.high == high_water(recipient),
         {:ok, :current} <- NotificationAuthority.validate(authorize, scan.community_versions) do
      {:ok, scan}
    else
      _ -> {:error, :unavailable}
    end
  end

  @doc "续读固定原成员上界。追加不扩大操作，其他事实变更或过期拒绝恢复。"
  def resume_read(recipient, stream, scan_id, authorize) do
    with %{id: ^scan_id, state: "reading", full_coverage: true} = scan <-
           Repo.one(scan_query(recipient, stream), prefix: @prefix),
         true <- fresh?(scan, scan.revision, source_revision(recipient), DateTime.utc_now()) do
      case NotificationAuthority.capture(authorize, []) do
        {:ok, revision, %MapSet{} = empty, _} when is_integer(revision) and revision > 0 ->
          cond do
            MapSet.size(empty) != 0 ->
              {:error, :unavailable}

            revision != scan.revision ->
              {:error, :stale_scan}

            true ->
              with {:ok, :current} <-
                     NotificationAuthority.validate(authorize, scan.community_versions) do
                {:ok, scan}
              end
          end

        _ ->
          {:error, :unavailable}
      end
    else
      _ -> {:error, :stale_scan}
    end
  end

  @doc "仅在标读事务内恢复同一份冻结证明，其他投影失效。"
  def keep_reading(scan, now) do
    query = from(s in "inbox_scans", where: s.id == ^scan.id and s.state == "invalid")
    source = source_revision(scan.recipient_id)

    {1, _} =
      Repo.update_all(query, [set: [state: "reading", source_revision: source, updated_at: now]],
        prefix: @prefix
      )

    {:ok, :pending}
  end

  defp high_water(recipient) do
    query =
      from(m in "message_members",
        where: m.recipient_id == ^recipient and m.active,
        select: max(m.id)
      )

    Repo.one(query, prefix: @prefix) || 0
  end

  defp start_or_resume(recipient, stream, revision, nil, authorize, now) do
    current = Repo.one(scan_query(recipient, stream), prefix: @prefix)
    source = source_revision(recipient)

    status =
      if current && fresh?(current, revision, source, now) do
        NotificationAuthority.validate(authorize, current.community_versions)
      else
        {:error, :stale_scan}
      end

    case status do
      {:ok, :current} when current.state == "reading" ->
        {:error, :unavailable}

      {:ok, :current} ->
        begin_scan(current, recipient, stream, revision, source, authorize, now, true)

      {:error, :stale_scan} ->
        begin_scan(current, recipient, stream, revision, source, authorize, now, false)

      error ->
        error
    end
  end

  defp start_or_resume(recipient, stream, revision, cursor, authorize, now)
       when is_binary(cursor) do
    with {:ok, {^recipient, ^stream, ^revision, id, source, anchor}} <-
           Phoenix.Token.decrypt(Endpoint, @salt, cursor),
         %{id: ^id, source_revision: ^source} = scan <-
           Repo.one(scan_query(recipient, stream), prefix: @prefix),
         true <-
           scan.state != "reading" and fresh?(scan, revision, source_revision(recipient), now),
         {:ok, :current} <- NotificationAuthority.validate(authorize, scan.community_versions) do
      {:ok, scan, anchor}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp begin_scan(current, recipient, stream, revision, source, authorize, now, reusable?) do
    high = high_water(recipient)

    if reusable? and
         (current.state == "scanning" or current.high == high) do
      {:ok, current, nil}
    else
      if current, do: close(current.id, now)

      backlog =
        from(s in "inbox_scans",
          where: s.recipient_id == ^recipient and s.stream == ^stream and s.state == "invalid"
        )

      if Repo.aggregate(backlog, :count, prefix: @prefix) > @invalid_limit do
        {:error, :backpressure}
      else
        id = Ecto.UUID.bingenerate()
        expires = DateTime.add(now, @ttl_seconds)
        versions = NotificationAuthority.initial(authorize)

        row = %{
          id: id,
          recipient_id: recipient,
          stream: stream,
          access_revision: revision,
          source_revision: source,
          community_versions: versions,
          member_high_water: high,
          full_coverage: true,
          state: "scanning",
          expires_at: expires,
          inserted_at: now,
          updated_at: now
        }

        Repo.insert_all("inbox_scans", [row], prefix: @prefix)

        {:ok,
         %{
           id: id,
           recipient_id: recipient,
           stream: stream,
           revision: revision,
           source_revision: source,
           community_versions: versions,
           high: high,
           after_id: 0,
           state: "scanning",
           full_coverage: true,
           expires_at: expires
         }, nil}
      end
    end
  end

  defp fresh?(scan, revision, source, now) do
    scan.revision == revision and scan.source_revision == source and
      DateTime.compare(scan.expires_at, now) == :gt
  end

  defp close(id, now) do
    Repo.update_all(
      from(s in "inbox_scans", where: s.id == ^id),
      [set: [state: "invalid", updated_at: now]],
      prefix: @prefix
    )
  end

  defp build(%{state: "ready"} = scan, _, _, _), do: {:ok, scan}

  defp build(scan, limit, authorize, now) do
    # 先用收件人游标固定本批成员，避免每批按整库事实连接后再截断。
    batch =
      from(member in "message_members",
        where:
          member.recipient_id == ^scan.recipient_id and member.active and
            member.id > ^scan.after_id and member.id <= ^scan.high,
        order_by: member.id,
        limit: ^limit,
        select:
          map(member, [
            :id,
            :message_id,
            :notice_id,
            :actor_id,
            :visible,
            :generation,
            :occurred_at
          ])
      )

    # 事实只按该成员的主键读取，避免规划器在恢复时反复扫描整张事实表。
    fact =
      from(n in "notice_facts",
        where: n.id == parent_as(:member).notice_id,
        limit: 1,
        select: %{id: n.id, withdrawn_at: n.withdrawn_at}
      )

    message =
      from(m in "messages",
        where: m.id == parent_as(:member).message_id,
        limit: 1,
        select: map(m, [:stream, :shape, :unread, :read_at, :read_through])
      )

    query =
      from(member in subquery(batch),
        as: :member,
        inner_lateral_join: message in subquery(message),
        on: true,
        inner_lateral_join: n in subquery(fact),
        on: true,
        order_by: member.id,
        select: %{
          eligible_stream: message.stream == ^scan.stream and is_nil(n.withdrawn_at),
          member_id: member.id,
          message_id: member.message_id,
          notice_id: n.id,
          actor_id: member.actor_id,
          visible: member.visible,
          group_unread: message.unread,
          generation: member.generation,
          time: member.occurred_at,
          unread:
            is_nil(message.read_at) and
              (message.shape == "single" or member.generation > message.read_through)
        }
      )

    batch = Repo.all(query, prefix: @prefix)
    rows = Enum.filter(batch, & &1.eligible_stream)
    revision = scan.revision

    with {:ok, ^revision, %MapSet{} = visible, by_notice} <-
           NotificationAuthority.capture(authorize, Enum.map(rows, & &1.notice_id)),
         {:ok, versions} <- NotificationAuthority.merge_all(scan.community_versions, by_notice) do
      rows = Enum.map(rows, &Map.put(&1, :eligible, MapSet.member?(visible, &1.notice_id)))

      full =
        scan.full_coverage and
          Enum.all?(rows, &(&1.visible == &1.eligible))

      reduce(scan, rows, now)
      done = length(batch) < limit or List.last(batch).member_id == scan.high
      after_id = if done, do: scan.high, else: List.last(batch).member_id
      state = if done, do: "ready", else: "scanning"

      {1, _} =
        Repo.update_all(
          from(s in "inbox_scans",
            where:
              s.id == ^scan.id and
                s.after_member_id == ^scan.after_id
          ),
          [
            set: [
              state: state,
              after_member_id: after_id,
              full_coverage: full,
              community_versions: versions,
              updated_at: now
            ]
          ],
          prefix: @prefix
        )

      {:ok,
       %{
         scan
         | state: state,
           after_id: after_id,
           full_coverage: full,
           community_versions: versions
       }}
    end
  end

  defp reduce(_, [], _), do: nil

  defp reduce(scan, rows, now) do
    allowed = Enum.filter(rows, & &1.eligible)
    counts = new_actors(scan, allowed)

    entries =
      for {id, batch} <- Enum.group_by(rows, & &1.message_id) do
        members = Enum.filter(batch, & &1.eligible)
        anchor = Enum.max_by(members, & &1.generation, fn -> hd(batch) end)

        %{
          scan_id: scan.id,
          recipient_id: scan.recipient_id,
          message_id: id,
          notice_id: anchor.notice_id,
          member_id: anchor.member_id,
          eligible: members != [],
          full_coverage: Enum.all?(batch, &(&1.visible == &1.eligible)),
          boundary: if(members != [], do: anchor.generation),
          actor_count: Map.get(counts, id, 0),
          activity_at: if(members != [], do: latest(members)),
          unread: Enum.any?(members, & &1.unread),
          inserted_at: now,
          updated_at: now
        }
      end

    conflict =
      from(e in "inbox_scan_entries",
        update: [
          set: [
            activity_at: fragment("GREATEST(?, EXCLUDED.activity_at)", e.activity_at),
            eligible: fragment("? OR EXCLUDED.eligible", e.eligible),
            full_coverage: fragment("? AND EXCLUDED.full_coverage", e.full_coverage),
            actor_count: e.actor_count + fragment("EXCLUDED.actor_count"),
            unread: fragment("? OR EXCLUDED.unread", e.unread),
            boundary: fragment("GREATEST(?, EXCLUDED.boundary)", e.boundary),
            member_id:
              fragment(
                "CASE WHEN EXCLUDED.eligible AND (NOT ? OR EXCLUDED.boundary > ?) THEN EXCLUDED.member_id ELSE ? END",
                e.eligible,
                e.boundary,
                e.member_id
              ),
            notice_id:
              fragment(
                "CASE WHEN EXCLUDED.eligible AND (NOT ? OR EXCLUDED.boundary > ?) THEN EXCLUDED.notice_id ELSE ? END",
                e.eligible,
                e.boundary,
                e.notice_id
              ),
            updated_at: ^now
          ]
        ]
      )

    Repo.insert_all("inbox_scan_entries", entries,
      prefix: @prefix,
      conflict_target: [:scan_id, :message_id],
      on_conflict: conflict
    )

    actors =
      allowed |> Enum.reject(&is_nil(&1.actor_id)) |> Enum.group_by(&{&1.message_id, &1.actor_id})

    data =
      for {{id, actor}, members} <- actors do
        %{
          scan_id: scan.id,
          message_id: id,
          actor_id: actor,
          activity_at: latest(members),
          unread: Enum.any?(members, & &1.unread),
          inserted_at: now,
          updated_at: now
        }
      end

    conflict =
      from(a in "inbox_scan_actors",
        update: [
          set: [
            activity_at: fragment("GREATEST(?, EXCLUDED.activity_at)", a.activity_at),
            unread: fragment("? OR EXCLUDED.unread", a.unread),
            updated_at: ^now
          ]
        ]
      )

    Repo.insert_all("inbox_scan_actors", data,
      prefix: @prefix,
      conflict_target: [:scan_id, :message_id, :actor_id],
      on_conflict: conflict
    )
  end

  # 每批只查本批演员，不扫描已归约的整组。未读组只统计未读贡献者。
  defp new_actors(scan, rows) do
    pairs =
      for row <- rows, row.actor_id != nil, row.unread or not row.group_unread do
        %{message_id: row.message_id, actor_id: row.actor_id, group_unread: row.group_unread}
      end

    pairs = Enum.uniq(pairs)

    if pairs == [] do
      %{}
    else
      query =
        from(
          p in values(pairs, %{message_id: :integer, actor_id: :integer, group_unread: :boolean}),
          left_join: a in "inbox_scan_actors",
          on: a.scan_id == ^scan.id and a.message_id == p.message_id and a.actor_id == p.actor_id,
          where: is_nil(a.actor_id) or (p.group_unread and not a.unread),
          select: p.message_id
        )

      Repo.all(query, prefix: @prefix) |> Enum.frequencies()
    end
  end

  defp latest(members), do: Enum.max(Enum.map(members, & &1.time), DateTime)

  defp present(%{state: "scanning"} = scan, _, _, _) do
    {:ok, %{entries: [], complete: false, pending: true, continuation: cursor(scan, nil)}}
  end

  defp present(scan, anchor, limit, authorize) do
    query =
      from(entry in "inbox_scan_entries",
        join: message in "messages",
        on: message.id == entry.message_id,
        where: entry.scan_id == ^scan.id and entry.eligible,
        order_by: [desc: entry.activity_at, desc: entry.message_id],
        limit: ^(limit + 1),
        select: %{
          id: entry.message_id,
          notice_id: entry.notice_id,
          member_id: entry.member_id,
          boundary: entry.boundary,
          actor_count: entry.actor_count,
          read: not entry.unread,
          activity_type: message.group_type,
          full_coverage: entry.full_coverage,
          activity_at: entry.activity_at
        }
      )

    rows = Repo.all(after_anchor(query, anchor), prefix: @prefix)
    {entries, remaining} = Enum.split(rows, limit)
    revision = scan.revision
    ids = Enum.map(entries, & &1.notice_id)

    with {:ok, ^revision, %MapSet{} = visible, by_notice} <-
           NotificationAuthority.capture(authorize, ids),
         {:ok, versions} <- NotificationAuthority.merge_all(scan.community_versions, by_notice),
         true <- versions == scan.community_versions,
         true <- MapSet.new(ids) == visible do
      next =
        if remaining != [] do
          last = List.last(entries)
          cursor(scan, {DateTime.to_unix(last.activity_at, :microsecond), last.id})
        end

      {:ok,
       %{
         entries: Enum.map(entries, &visible_entry(&1, scan, by_notice)),
         pending: false,
         complete: is_nil(next),
         continuation: next
       }}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp visible_entry(entry, scan, by_notice) do
    reference =
      if entry.full_coverage do
        NotificationRead.verified_token(
          scan.recipient_id,
          entry,
          scan.revision,
          Map.get(by_notice, entry.notice_id)
        )
      end

    entry
    |> Map.drop([:notice_id, :member_id, :boundary, :full_coverage])
    |> Map.put(:read_ref, reference)
  end

  defp cursor(scan, anchor) do
    Phoenix.Token.encrypt(
      Endpoint,
      @salt,
      {scan.recipient_id, scan.stream, scan.revision, scan.id, scan.source_revision, anchor}
    )
  end

  defp after_anchor(query, nil), do: query

  defp after_anchor(query, {micros, id}) do
    time = DateTime.from_unix!(micros, :microsecond)

    from(e in query,
      where: e.activity_at < ^time or (e.activity_at == ^time and e.message_id < ^id)
    )
  end

  @doc "按收件人、分类及过期工作逐批回收归约行，单次最多删除 limit 条子项。"
  def cleanup(recipient, stream, limit)
      when stream in ["mention", "notification"] and limit in 1..500 do
    locked(recipient, fn now ->
      invalid =
        from(s in "inbox_scans",
          where:
            s.recipient_id == ^recipient and s.stream == ^stream and
              (s.state == "invalid" or s.expires_at <= ^now),
          order_by: [asc: s.expires_at, asc: s.id],
          select: s.id,
          limit: 1
        )

      case Repo.one(invalid, prefix: @prefix) do
        nil ->
          {:ok, :empty}

        id ->
          close(id, now)
          GroupherServer.Messaging.NotificationRead.interrupt_scan(recipient, stream, id, now)
          removed = prune(id, limit)
          {:ok, removed}
      end
    end)
  end

  defp prune(id, limit) do
    actors =
      from(a in "inbox_scan_actors",
        where: a.scan_id == ^id,
        order_by: [a.message_id, a.actor_id],
        limit: ^limit,
        select: %{message_id: a.message_id, actor_id: a.actor_id}
      )

    {count, _} =
      Repo.delete_all(
        from(a in "inbox_scan_actors",
          join: selected in subquery(actors),
          on: a.message_id == selected.message_id and a.actor_id == selected.actor_id,
          where: a.scan_id == ^id
        ),
        prefix: @prefix
      )

    if count < limit do
      remaining = limit - count

      entries =
        from(e in "inbox_scan_entries",
          where: e.scan_id == ^id,
          order_by: e.message_id,
          limit: ^remaining,
          select: e.message_id
        )

      {deleted, _} =
        Repo.delete_all(
          from(e in "inbox_scan_entries",
            where: e.scan_id == ^id and e.message_id in subquery(entries)
          ),
          prefix: @prefix
        )

      if deleted < remaining do
        Repo.delete_all(from(s in "inbox_scans", where: s.id == ^id), prefix: @prefix)
      end

      count + deleted
    else
      count
    end
  end
end
