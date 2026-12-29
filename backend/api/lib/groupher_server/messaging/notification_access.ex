defmodule GroupherServer.Messaging.NotificationAccess do
  @moduledoc """
  按当前权威来源复核一批站内事实。缺失的来源合同拒绝整批。

      候选事实 -> 来源领域 -> 当前可见集合
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Messaging, Repo, Subs}
  alias Accounts.Model.User
  alias Messaging.{NotificationScan, NotificationSnapshot, NotificationStore}

  @doc "原关系撤销在收件人锁内推进授权修订。独立新增仅进入下一轮成员水位。"
  def changed_in_transaction(:user_followed, %{recipient: recipient})
      when is_integer(recipient) and recipient > 0 do
    if Repo.in_transaction?(), do: {:ok, :appended}, else: {:error, :transaction_required}
  end

  def changed_in_transaction(:user_unfollowed, %{recipient: recipient} = payload)
      when is_integer(recipient) and recipient > 0 do
    if Repo.in_transaction?() do
      now = DateTime.utc_now()

      with {:ok, :invalidated} <-
             NotificationScan.invalidate_access_in_transaction([recipient], now) do
        hide_removed_relation(payload)
      end
    else
      {:error, :transaction_required}
    end
  end

  defp hide_removed_relation(payload) do
    event = %{
      recipient_id: payload.recipient,
      actor_id: payload.actor,
      source: {:follow, payload.relation_ref},
      scope: {:none, 0},
      occurred_at: DateTime.from_unix!(payload.created),
      proof: :hidden
    }

    # 尚未投递时没有可隐藏的行。终局记录仍由原事件消费者负责。
    case NotificationStore.visibility(event) do
      {:ok, result} when result in [:hidden, :unavailable] -> {:ok, :invalidated}
      {:error, _} = error -> error
    end
  end

  @doc "在收件人锁内读取当前授权版本，首次变更前为初始代次。"
  def authorize(recipient, ids) do
    with {:ok, visible} <- visible(recipient, ids) do
      {:ok, revision(recipient), visible}
    end
  end

  @doc "收件人锁内核对关注、原请求与社区首发，校验当前社区版本。"
  def scoped_authorizer(recipient) do
    fn
      :facts, ids ->
        scoped_facts(recipient, ids)

      :versions, versions ->
        {private, versions} =
          Map.split_with(versions, fn {key, _} -> String.starts_with?(key, "private:") end)

        {bindings, versions} =
          Map.split_with(versions, fn {key, _} ->
            String.starts_with?(key, "binding:")
          end)

        {references, communities} =
          Map.split_with(versions, fn {key, _} -> String.starts_with?(key, "reference:") end)

        {tags, communities} =
          Map.split_with(communities, fn {key, _} -> String.starts_with?(key, "tag:") end)

        {articles, communities} =
          Map.split_with(communities, fn {key, _} ->
            String.starts_with?(key, "article:")
          end)

        with {:ok, :current} <- NotificationSnapshot.verify_tag_versions(tags),
             {:ok, :current} <- CMS.verify_reference_inbox_versions(references),
             {:ok, :current} <- NotificationSnapshot.verify_private_versions(private),
             {:ok, :current} <- NotificationSnapshot.verify_article_lifecycles(articles),
             {:ok, :current} <-
               CMS.verify_article_inbox_community_versions(
                 Map.new(communities, fn {id, version} -> {String.to_integer(id), version} end)
               ) do
          NotificationSnapshot.verify_binding_visibility(
            Map.new(bindings, fn {"binding:" <> id, state} -> {String.to_integer(id), state} end)
          )
        end
    end
  end

  defp revision(recipient) do
    query =
      from(r in "inbox_revisions", where: r.recipient_id == ^recipient, select: r.access_revision)

    Repo.one(query, prefix: "messaging") || 1
  end

  @doc "只读取本人仍有效的原事实，结果不返回未授权内容。"
  def visible(recipient, ids)
      when is_integer(recipient) and is_list(ids) and length(ids) <= 500 do
    rows = facts(recipient, ids)
    grouped = Enum.group_by(rows, &source/1)

    with true <- length(rows) == length(Enum.uniq(ids)),
         true <- Enum.all?(Map.keys(grouped), &(&1 == :follow)),
         {:ok, follows} <- follow_access(recipient, Map.get(grouped, :follow, [])) do
      {:ok, follows}
    else
      _ -> {:error, :unavailable}
    end
  end

  def visible(_, _), do: {:error, :unavailable}

  defp facts(_recipient, []), do: []

  defp facts(recipient, ids) do
    query =
      from(n in "notice_facts",
        join: m in "message_members",
        on: m.notice_id == n.id and m.active and m.recipient_id == n.recipient_id,
        join: message in "messages",
        on: message.id == m.message_id and message.recipient_id == n.recipient_id,
        where: n.recipient_id == ^recipient and n.id in ^ids and is_nil(n.withdrawn_at),
        left_join: reason in "notice_reasons",
        on: reason.notice_id == n.id and reason.type == "request" and is_nil(reason.revoked_at),
        select: %{
          reason_ref: reason.instance_ref,
          read:
            not is_nil(message.read_at) or
              (message.shape == "group" and m.generation <= message.read_through),
          group: {message.group_type, message.target_type, message.target_ref},
          member_visible: m.visible,
          stream: message.stream,
          shape: message.shape,
          notice_id: n.id,
          actor_id: m.actor_id,
          occurred_at: n.occurred_at,
          scope: {n.scope_type, n.scope_ref},
          occurrence: {n.occurrence_type, n.occurrence_ref}
        }
      )

    Repo.all(query, prefix: "messaging")
  end

  defp scoped_facts(recipient, ids)
       when is_integer(recipient) and recipient > 0 and is_list(ids) and length(ids) <= 500 do
    rows = facts(recipient, ids)
    {follows, other} = Enum.split_with(rows, &(source(&1) == :follow))
    {publications, rest} = Enum.split_with(other, &(source(&1) == :publication))
    {posts, rest} = Enum.split_with(rest, &(source(&1) == :post_publication))
    {interactions, rest} = Enum.split_with(rest, &(source(&1) == :interaction))
    {tickets, rest} = Enum.split_with(rest, &(source(&1) == :ticket))
    {tags, rest} = Enum.split_with(rest, &(source(&1) == :tag))
    {comments, rest} = Enum.split_with(rest, &(source(&1) == :comment))
    {solutions, requests} = Enum.split_with(rest, &(source(&1) == :solution))

    with true <- Repo.in_transaction?() and length(rows) == length(Enum.uniq(ids)),
         {:ok, follow_ids} <- follow_access(recipient, follows),
         {:ok, publication_ids, publication_versions} <-
           publication_access(recipient, publications),
         {:ok, {post_ids, post_versions, _}} <- post_access(recipient, posts),
         {:ok, interaction_ids, interaction_versions} <-
           interaction_access(recipient, interactions),
         {:ok, ticket_ids, ticket_versions} <- ticket_access(recipient, tickets),
         {:ok, {tag_ids, tag_versions, _}} <- tag_proofs(recipient, tags),
         {:ok, comment_ids, comment_versions} <- comment_access(recipient, comments),
         {:ok, solution_ids, solution_versions} <- solution_access(recipient, solutions),
         {:ok, request_ids, versions} <- request_access(recipient, requests) do
      proofs =
        Map.new(follows, &{&1.notice_id, %{}})
        |> Map.merge(versions)
        |> Map.merge(publication_versions)
        |> Map.merge(post_versions)
        |> Map.merge(interaction_versions)
        |> Map.merge(ticket_versions)
        |> Map.merge(tag_versions)
        |> Map.merge(comment_versions)
        |> Map.merge(solution_versions)

      visible =
        follow_ids
        |> MapSet.union(request_ids)
        |> MapSet.union(publication_ids)
        |> MapSet.union(post_ids)
        |> MapSet.union(interaction_ids)
        |> MapSet.union(ticket_ids)
        |> MapSet.union(tag_ids)
        |> MapSet.union(comment_ids)
        |> MapSet.union(solution_ids)

      {:ok, revision(recipient), visible, proofs}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp scoped_facts(_, _), do: {:error, :unavailable}

  defp tag_proofs(_, []), do: {:ok, {MapSet.new(), %{}, %{}}}

  defp tag_proofs(recipient, rows) do
    {revoked, active} =
      rows
      |> with_confirmed_reasons()
      |> Enum.split_with(&match?(%{reasons: [], revoked_evidence: true}, &1))

    with {:ok, {ids, versions, locations}} <- active_tag_proofs(recipient, active) do
      hidden = Map.new(revoked, &{&1.notice_id, %{}})
      {:ok, {ids, Map.merge(versions, hidden), locations}}
    end
  end

  defp active_tag_proofs(_, []), do: {:ok, {MapSet.new(), %{}, %{}}}

  defp active_tag_proofs(recipient, rows) do
    with true <- Enum.all?(rows, &valid_tag_row?/1),
         {:ok, tags} <- NotificationSnapshot.tag_versions(Enum.map(rows, &elem(&1.scope, 1))),
         {:ok, {ids, versions, locations}} <- CMS.article_edit_topic_proofs(recipient, rows) do
      versions =
        Map.new(rows, fn row ->
          scope = elem(row.scope, 1)

          {row.notice_id,
           Map.put(Map.fetch!(versions, row.notice_id), "tag:#{scope}", tags[scope])}
        end)

      {:ok, {ids, versions, locations}}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp valid_tag_row?(%{
         scope: {"binding", _},
         shape: "single",
         stream: "notification",
         group: {nil, nil, nil},
         reasons: [_ | _] = reasons
       }) do
    Enum.all?(reasons, &topic_reason?/1)
  end

  defp valid_tag_row?(_), do: false

  @doc "仅在本人原标签事实仍有读取依据时返回文章定位。"
  def tag_location(recipient, id) do
    with [%{occurrence: {"tag", _}} = row] <- facts(recipient, [id]),
         {:ok, {ids, versions, locations}} <- tag_proofs(recipient, [row]),
         true <- MapSet.member?(ids, id),
         {:ok, :current} <- scoped_authorizer(recipient).(:versions, versions[id]),
         {:ok, location} <- Map.fetch(locations, id) do
      {:ok, location}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp comment_access(_, []), do: {:ok, MapSet.new(), %{}}

  defp comment_access(recipient, rows) do
    # 已撤回的 Single 可保留原成员供合并重放。该成员在列表中没有披露资格。
    {revoked_edits, rows} =
      rows
      |> with_confirmed_reasons()
      |> Enum.split_with(
        &match?(%{occurrence: {"edit", _}, reasons: [], revoked_evidence: true}, &1)
      )

    {edits, comments} =
      Enum.split_with(rows, &match?(%{occurrence: {"edit", _}}, &1))

    {direct, subscriptions} = Enum.split_with(comments, &direct_comment_reason?/1)

    direct =
      for row <- direct do
        Map.update!(
          row,
          :reasons,
          &Enum.filter(&1, fn reason -> direct_comment_reason?(reason) end)
        )
      end

    with {:ok, {article_edits, comment_edits}} <- article_edit_rows(recipient, edits),
         {:ok, comment_ids, comment_versions} <-
           direct_comment_access(recipient, direct ++ comment_edits),
         {:ok, subscription_ids, subscription_versions} <-
           resource_access(
             recipient,
             subscriptions,
             "comment",
             &Subs.verify_post_comment_reads_in_transaction/2
           ),
         {:ok, {edit_ids, edit_versions, _}} <- article_edit_access(recipient, article_edits) do
      ids = comment_ids |> MapSet.union(subscription_ids) |> MapSet.union(edit_ids)

      versions =
        revoked_edits
        |> Map.new(&{&1.notice_id, %{}})
        |> Map.merge(comment_versions)
        |> Map.merge(subscription_versions)
        |> Map.merge(edit_versions)

      {:ok, ids, versions}
    end
  end

  defp direct_comment_reason?(%{reasons: reasons}) do
    Enum.any?(reasons, &direct_comment_reason?/1)
  end

  defp direct_comment_reason?({type, _, _}), do: type in ["comment", "reply", "mention"]

  defp direct_comment_access(_, []), do: {:ok, MapSet.new(), %{}}

  defp direct_comment_access(recipient, rows), do: CMS.comment_inbox_proofs(recipient, rows)

  defp article_edit_rows(_, []), do: {:ok, {[], []}}

  defp article_edit_rows(recipient, rows) do
    {topics, others} = Enum.split_with(rows, &topic_edit?/1)

    with {:ok, ids} <- CMS.article_edit_inbox_notice_ids(recipient, others) do
      {articles, comments} = Enum.split_with(others, &MapSet.member?(ids, &1.notice_id))
      {:ok, {topics ++ articles, comments}}
    end
  end

  defp topic_edit?(%{occurrence: {"edit", _}, reasons: reasons}) do
    Enum.any?(reasons, &topic_reason?/1)
  end

  defp topic_edit?(_), do: false

  defp topic_reason?({type, _, _}), do: type in ["subscription", "subscription_history"]

  defp edit_reasons(rows, select) do
    for row <- rows, reasons = Enum.filter(row.reasons, select), reasons != [] do
      %{row | reasons: reasons}
    end
  end

  defp article_edit_access(_, []), do: {:ok, {MapSet.new(), %{}, %{}}}

  defp article_edit_access(recipient, rows) do
    direct = edit_reasons(rows, &(not topic_reason?(&1)))
    subscriptions = edit_reasons(rows, &topic_reason?/1)

    with {:ok, {visible, versions, locations}} <- CMS.article_edit_inbox_proofs(recipient, direct),
         {:ok, {topic_ids, topic_versions, topic_locations}} <-
           article_subscription_access(recipient, subscriptions),
         true <- compatible?(versions, topic_versions) and compatible?(locations, topic_locations) do
      initial = Map.new(rows, &{&1.notice_id, %{}})

      {:ok,
       {MapSet.union(visible, topic_ids),
        initial |> Map.merge(versions) |> Map.merge(topic_versions),
        Map.merge(locations, topic_locations)}}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp article_subscription_access(_, []), do: {:ok, {MapSet.new(), %{}, %{}}}

  defp article_subscription_access(recipient, rows) do
    with {:ok, refs} <- CMS.reference_inbox_reasons(recipient, rows),
         references = edit_reasons(rows, &MapSet.member?(refs, elem(&1, 1))),
         rows = edit_reasons(rows, &(not MapSet.member?(refs, elem(&1, 1)))),
         {:ok, {ref_ids, ref_versions, ref_locations}} <-
           CMS.reference_inbox_proofs(recipient, references),
         {:ok, doc_ids} <- CMS.doc_subscription_notice_ids(rows),
         {docs, topics} = Enum.split_with(rows, &MapSet.member?(doc_ids, &1.notice_id)),
         {:ok, {doc_visible, doc_versions, doc_locations}} <-
           CMS.doc_subscription_inbox_proofs(recipient, docs),
         {:ok, {topic_visible, topic_versions, topic_locations}} <-
           CMS.article_edit_topic_proofs(recipient, topics) do
      {:ok,
       {doc_visible |> MapSet.union(topic_visible) |> MapSet.union(ref_ids),
        doc_versions |> Map.merge(topic_versions) |> Map.merge(ref_versions),
        doc_locations |> Map.merge(topic_locations) |> Map.merge(ref_locations)}}
    end
  end

  defp compatible?(left, right) do
    Enum.all?(right, fn {key, value} ->
      case Map.get(left, key) do
        previous when is_map(previous) and is_map(value) ->
          Enum.all?(previous, fn {id, version} -> Map.get(value, id, version) == version end)

        previous ->
          is_nil(previous) or previous == value
      end
    end)
  end

  @doc "区分文章编辑与评论编辑，并返回同一原资格许可的文章定位。"
  def edit_location(recipient, id) do
    with [row] <- facts(recipient, [id]) |> with_confirmed_reasons(),
         {:ok, {edits, comments}} <- article_edit_rows(recipient, [row]),
         {:ok, {visible, versions, locations}} <- article_edit_access(recipient, edits) do
      case comments do
        [_] ->
          {:ok, :comment}

        [] ->
          with true <- MapSet.member?(visible, id),
               {:ok, version} <- Map.fetch(versions, id),
               authorize = scoped_authorizer(recipient),
               {:ok, :current} <- authorize.(:versions, version),
               {:ok, location} <- Map.fetch(locations, id) do
            {:ok, location}
          else
            _ -> {:error, :unavailable}
          end
      end
    else
      _ -> {:error, :unavailable}
    end
  end

  @doc "同一原 P1 授权器提供收件人锁内的已获准公开定位。"
  def post_location(recipient, notice_id) do
    with [row] <- facts(recipient, [notice_id]),
         :post_publication <- source(row),
         {:ok, {visible, versions, locations}} <- post_access(recipient, [row]),
         true <- MapSet.member?(visible, notice_id),
         {:ok, location} <- Map.fetch(locations, notice_id),
         {:ok, version} <- Map.fetch(versions, notice_id),
         authorize = scoped_authorizer(recipient),
         {:ok, :current} <- authorize.(:versions, version) do
      {:ok, location}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp post_access(_, []), do: {:ok, {MapSet.new(), %{}, %{}}}

  defp post_access(recipient, rows) do
    rows = with_confirmed_reasons(rows)

    with {:ok, {publications, posts}} <- article_publication_rows(recipient, rows),
         {:ok, {publication_ids, publication_versions, publication_locations}} <-
           article_edit_access(recipient, publications),
         {:ok, refs} <- CMS.reference_inbox_reasons(recipient, posts),
         references = edit_reasons(posts, &MapSet.member?(refs, elem(&1, 1))),
         posts =
           Enum.map(posts, fn row ->
             %{row | reasons: Enum.reject(row.reasons, &MapSet.member?(refs, elem(&1, 1)))}
           end),
         {:ok, {ref_ids, ref_versions, ref_locations}} <-
           CMS.reference_inbox_proofs(recipient, references),
         {:ok, {visible, versions, locations}} <- CMS.post_inbox_proofs(recipient, posts),
         true <- compatible?(versions, ref_versions) and compatible?(locations, ref_locations) do
      initial = Map.new(rows, &{&1.notice_id, %{}})

      {:ok,
       {visible |> MapSet.union(publication_ids) |> MapSet.union(ref_ids),
        initial
        |> Map.merge(versions)
        |> Map.merge(publication_versions)
        |> Map.merge(ref_versions),
        locations |> Map.merge(publication_locations) |> Map.merge(ref_locations)}}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp article_publication_rows(recipient, rows) do
    candidates =
      Enum.map(rows, fn
        %{reasons: [], revoked_publication_mentions: [reason]} = row ->
          %{row | reasons: [reason]}

        row ->
          row
      end)

    with {:ok, ids} <- CMS.article_edit_inbox_notice_ids(recipient, candidates),
         {:ok, docs} <-
           CMS.doc_subscription_notice_ids(edit_reasons(candidates, &topic_reason?/1)) do
      ids = MapSet.union(ids, docs)
      publications = Enum.filter(candidates, &MapSet.member?(ids, &1.notice_id))
      posts = Enum.reject(rows, &MapSet.member?(ids, &1.notice_id))
      {:ok, {publications, posts}}
    end
  end

  defp with_confirmed_reasons(rows) do
    ids = Enum.map(rows, & &1.notice_id)

    article_mention_ids =
      for %{occurrence: {type, _}, notice_id: id} <- rows,
          type in ["edit", "publication"],
          do: id

    tag_ids = for %{occurrence: {"tag", _}, notice_id: id} <- rows, do: id
    ticket_ids = for %{occurrence: {"ticket", _}, notice_id: id} <- rows, do: id

    read_post_ids =
      for %{occurrence: {type, _}, scope: {"binding", _}, read: true, notice_id: id} <- rows,
          type in ["publication", "edit", "tag", "ticket"],
          do: id

    confirmed =
      Repo.all(
        from(r in "notice_reasons",
          where: r.notice_id in ^ids and not is_nil(r.confirmed_at),
          where:
            is_nil(r.revoked_at) or (r.notice_id in ^article_mention_ids and r.type == "mention") or
              (r.notice_id in ^tag_ids and r.type == "subscription") or
              (r.notice_id in ^read_post_ids and r.type == "subscription") or
              (r.notice_id in ^ticket_ids and r.type in ["ticket", "subscription"]),
          select: {r.notice_id, r.type, r.instance_ref, r.inbox_generation, r.revoked_at}
        ),
        prefix: "messaging"
      )
      |> Enum.group_by(&elem(&1, 0))

    Enum.map(rows, fn row ->
      {active, revoked} =
        confirmed |> Map.get(row.notice_id, []) |> Enum.split_with(&is_nil(elem(&1, 4)))

      reasons = Enum.map(active, fn {_, type, ref, generation, _} -> {type, ref, generation} end)

      history =
        for {_, "subscription", ref, generation, _} <- revoked,
            row.read or not match?({"tag", _}, row.occurrence),
            do: {"subscription_history", ref, generation}

      revoked_publication_mentions =
        for {_, "mention", ref, generation, _} <- revoked,
            match?({"publication", _}, row.occurrence),
            do: {"mention", ref, generation}

      Map.merge(row, %{
        reasons: reasons ++ history,
        revoked_evidence: revoked != [],
        revoked_publication_mentions: revoked_publication_mentions
      })
    end)
  end

  defp solution_access(recipient, rows) do
    resource_access(
      recipient,
      rows,
      "resource_change",
      &Subs.verify_post_solution_reads_in_transaction/2
    )
  end

  defp resource_access(_, [], _, _), do: {:ok, MapSet.new(), %{}}

  defp resource_access(recipient, rows, type, verify) do
    with {:ok, origins} <- resource_origins(rows, type),
         {:ok, versions} <- CMS.solution_inbox_scope_versions(origins),
         {:ok, proofs} <- resource_proofs(recipient, origins, verify),
         {:ok, eligible_scope} <- CMS.solution_inbox_viewer_proofs(recipient, proofs) do
      visible =
        for {%{stream: "notification"} = row, anchor, revoked} <- origins,
            %{access: :public, eligibility: eligibility} <- [proofs[anchor.match_ref]],
            MapSet.member?(eligible_scope, anchor.match_ref),
            (eligibility == :eligible and not revoked) or row.read,
            into: MapSet.new(),
            do: row.notice_id

      {:ok, visible, versions}
    end
  end

  defp resource_origins(rows, type) do
    ids = Enum.map(rows, & &1.notice_id)

    reasons =
      Repo.all(
        from(r in "notice_reasons",
          where:
            r.notice_id in ^ids and r.type in ["subscription", "mention"] and
              not is_nil(r.confirmed_at),
          select:
            {r.notice_id, r.type, r.instance_ref, r.inbox_generation, not is_nil(r.revoked_at)}
        ),
        prefix: "messaging"
      )
      |> Enum.group_by(&elem(&1, 0))

    Enum.reduce_while(rows, {:ok, []}, fn row, {:ok, acc} ->
      with %{
             scope: {"binding", scope},
             occurrence: {^type, ref},
             shape: "single",
             group: {nil, nil, nil}
           } <- row,
           confirmed = Map.get(reasons, row.notice_id, []),
           matches =
             for(
               {_, "subscription", ref, generation, revoked} <- confirmed,
               do: {ref, generation, revoked}
             ),
           [_ | _] <- matches,
           true <- resource_presentation?(row, type, confirmed, matches),
           true <-
             Enum.all?(matches, fn {_, generation, _} ->
               is_integer(generation) and generation > 0
             end) do
        origins =
          Enum.map(matches, fn {match_ref, generation, revoked} ->
            anchor = %{
              match_ref: match_ref,
              scope_ref: scope,
              occurrence_ref: ref,
              actor_id: row.actor_id,
              occurred_at: row.occurred_at,
              generation: generation
            }

            {row, anchor, revoked}
          end)

        {:cont, {:ok, origins ++ acc}}
      else
        _ -> {:halt, {:error, :invalid_source}}
      end
    end)
  end

  defp resource_presentation?(%{stream: "notification"}, _, _, _), do: true

  # 已撤销的提及 Single 保留成员供重放。只有原确认理由均已终止才识别这一历史形态。
  defp resource_presentation?(
         %{stream: "mention", member_visible: false},
         "comment",
         reasons,
         matches
       ) do
    mentions = for {_, "mention", _, _, revoked} <- reasons, do: revoked
    mentions != [] and Enum.all?(mentions) and Enum.all?(matches, &elem(&1, 2))
  end

  defp resource_presentation?(_, _, _, _), do: false

  defp resource_proofs(recipient, origins, verify) do
    origins
    |> Enum.map(&elem(&1, 1))
    |> Enum.chunk_every(100)
    |> Enum.reduce_while({:ok, %{}}, fn anchors, {:ok, acc} ->
      case verify.(recipient, anchors) do
        {:ok, proofs} -> {:cont, {:ok, Map.merge(acc, proofs)}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp ticket_access(_, []), do: {:ok, MapSet.new(), %{}}

  defp ticket_access(recipient, rows) do
    rows = with_confirmed_reasons(rows)

    roles =
      for row <- rows, {"ticket", ref, sequence} <- row.reasons do
        Map.merge(row, %{reason_ref: ref, sequence: sequence})
      end

    subscribed = edit_reasons(rows, &topic_reason?/1)

    with true <- Enum.all?(rows, &(&1.reasons != [] or &1.revoked_evidence)),
         {:ok, role_ids, role_versions} <- CMS.ticket_inbox_proofs(recipient, roles),
         {:ok, origins} <- resource_origins(subscribed, "ticket"),
         {:ok, versions} <- CMS.solution_inbox_scope_versions(origins),
         {:ok, proofs} <-
           resource_proofs(recipient, origins, &Subs.verify_ticket_reads_in_transaction/2) do
      ids =
        for {row, anchor, revoked} <- origins,
            %{access: :public, eligibility: eligibility} <- [proofs[anchor.match_ref]],
            (eligibility == :eligible and not revoked) or row.read,
            into: role_ids,
            do: row.notice_id

      {:ok, ids, Map.merge(role_versions, versions)}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp interaction_access(_, []), do: {:ok, MapSet.new(), %{}}
  defp interaction_access(recipient, rows), do: CMS.interaction_inbox_proofs(recipient, rows)

  defp publication_access(_, []), do: {:ok, MapSet.new(), %{}}

  defp publication_access(recipient, rows) do
    NotificationSnapshot.authorized(recipient, {:scoped, Enum.map(rows, & &1.notice_id)})
  end

  @doc "已核实来源的请求只在收件人锁内消费。终态结果无读权限时只收回旧发生。"
  def record_request_fact_in_transaction(%{source: {:request, _, _, _, _, _}} = fact, state)
      when state in [:current, :superseded] do
    if Repo.in_transaction?() do
      deliver_request(fact, state)
    else
      {:error, :transaction_required}
    end
  end

  defp deliver_request(fact, :superseded) do
    NotificationStore.withdraw(Map.put(fact, :proof, :withdrawn))
  end

  defp deliver_request(fact, :current) do
    {:request, type, id, revision, event, action} = fact.source
    {scope, scope_ref} = fact.scope
    ref = "#{type}:#{id}:#{revision}:#{event}"

    row = %{
      notice_id: ref,
      scope: {Atom.to_string(scope), scope_ref},
      occurrence: {"request", ref},
      actor_id: fact.actor_id,
      occurred_at: fact.occurred_at,
      reason_ref: "#{ref}:#{action}"
    }

    with {:ok, visible, _} <- request_access(fact.recipient_id, [row]) do
      if MapSet.member?(visible, ref) do
        NotificationStore.create_batch([Map.put(fact, :proof, :confirmed)])
      else
        {:ok, :suppressed}
      end
    end
  end

  defp request_access(_, []), do: {:ok, MapSet.new(), %{}}

  defp request_access(recipient, rows) do
    with {:ok, groups} <- group_requests(rows),
         {:ok, _} <- CMS.verify_request_inbox_sources(recipient, rows),
         %User{} = actor <- Repo.get(User, recipient),
         {:ok, article} <- request_proofs(actor, groups, :article_co_author),
         {:ok, community} <- request_proofs(actor, groups, :community_admin) do
      proof = Map.merge(article, community)

      visible =
        for {notice, {true, _, _}} <- proof, into: MapSet.new(), do: notice

      versions =
        Map.new(proof, fn
          {notice, {true, versions, %DateTime{} = deadline}} ->
            {notice,
             Map.put(versions, "request_expires_at", DateTime.to_unix(deadline, :microsecond))}

          {notice, {_, versions, _}} ->
            {notice, versions}
        end)

      {:ok, visible, versions}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp group_requests(rows) do
    Enum.reduce_while(rows, {:ok, %{}}, fn row, {:ok, groups} ->
      case parse_request(row) do
        {:ok, type, occurrence} ->
          item = {row.notice_id, occurrence}
          {:cont, {:ok, Map.update(groups, type, [item], &[item | &1])}}

        {:error, _} = error ->
          {:halt, error}
      end
    end)
  end

  defp request_proofs(actor, groups, type) do
    case Map.get(groups, type, []) do
      [] ->
        {:ok, %{}}

      notices ->
        keys = Enum.map(notices, &elem(&1, 1))

        with {:ok, proofs} <- load_request_proofs(actor, type, keys),
             true <- Enum.all?(keys, &Map.has_key?(proofs, &1)) do
          {:ok, Map.new(notices, fn {notice, key} -> {notice, Map.fetch!(proofs, key)} end)}
        else
          _ -> {:error, :unavailable}
        end
    end
  end

  defp load_request_proofs(actor, :article_co_author, keys) do
    CMS.article_co_author_inbox_proofs(actor, keys)
  end

  defp load_request_proofs(actor, :community_admin, keys) do
    CMS.community_admin_inbox_proofs(actor, keys)
  end

  defp parse_request(%{scope: {"shared", 0}, occurrence: {"request", ref}}) do
    with {:ok, {id, revision, event}} <- parse_occurrence(ref, "article_co_author") do
      {:ok, :article_co_author, {id, revision, event}}
    end
  end

  defp parse_request(%{scope: {"community", id}, occurrence: {"request", ref}}) when id > 0 do
    with {:ok, {request, revision, event}} <- parse_occurrence(ref, "community_admin") do
      {:ok, :community_admin, {request, id, revision, event}}
    end
  end

  defp parse_request(_), do: {:error, :unavailable}

  defp parse_occurrence(ref, type) do
    with [^type, id, revision, event] <- String.split(ref, ":"),
         {:ok, ^id} <- Ecto.UUID.cast(id),
         {number, ""} when number in 1..9_223_372_036_854_775_807 <- Integer.parse(revision),
         true <- Integer.to_string(number) == revision,
         event when not is_nil(event) <-
           Enum.find([:created, :decided, :cancelled, :expired], &(to_string(&1) == event)) do
      {:ok, {id, number, event}}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp source(%{scope: {"none", 0}, occurrence: {"follow", _}}), do: :follow

  defp source(%{scope: {"community", id}, occurrence: {"publication", _}}) when id > 0 do
    :publication
  end

  # CMS 事实须等待对应范围的权威修订，账户关系修订不能代替。
  defp source(%{scope: {"binding", id}, occurrence: {"publication", _}}) when id > 0 do
    :post_publication
  end

  defp source(%{occurrence: {type, _}}) when type in ["comment", "edit"], do: :comment
  defp source(%{occurrence: {"tag", _}}), do: :tag
  defp source(%{occurrence: {"ticket", _}}), do: :ticket
  defp source(%{occurrence: {"resource_change", "solution:" <> _}}), do: :solution
  defp source(%{occurrence: {"interaction", _}}), do: :interaction
  defp source(_), do: :unknown

  defp follow_access(_, []), do: {:ok, MapSet.new()}

  defp follow_access(recipient, rows) do
    candidates =
      for %{occurrence: {"follow", ref}} = row <- rows,
          {id, ""} <- [Integer.parse(ref)],
          id in 1..9_223_372_036_854_775_807,
          Integer.to_string(id) == ref do
        Map.put(row, :relation_ref, id)
      end

    if length(candidates) == length(rows) do
      Accounts.visible_follow_notices(recipient, candidates)
    else
      {:error, :unavailable}
    end
  end
end
