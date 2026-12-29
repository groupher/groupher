defmodule GroupherServer.CMS.Comments.NoticeAccess do
  @moduledoc """
  收件人锁内批量复核 Post 评论、回复和编辑提及。只读原来源，禁止反向锁定文章。

      已确认成员 -> 原发生和角色 -> 连续绑定与当前 Gate -> 本人可见集合
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, EventHub, Messaging, Repo}
  alias Accounts.Model.User
  alias CMS.Comments.NoticeFact
  alias CMS.Gate.Context.Scope
  alias CMS.Model.{Article, BindingInstance, Comment, CommentBody, CommentReply, Community}
  alias CMS.Model.{ArticleBindingTrash, CommunityLifecycle, Mentions.Receipt, Mentions.Relation}

  @doc "只授权本人且原证明完整的记录，缺证拒绝整批。"
  def visible(recipient, rows) when is_integer(recipient) and length(rows) <= 500 do
    with true <- Repo.in_transaction?() and NoticeFact.enabled?(%Comment{thread: :post}),
         %User{} = viewer <- Repo.get(User, recipient),
         {:ok, origins} <- origins(recipient, rows),
         {:ok, _} <-
           Messaging.comment_history_in_transaction(
             recipient,
             Enum.map(origins, &elem(&1, 1).payload)
           ),
         {:ok, ids, versions} <- current_access(viewer, origins) do
      {:ok, ids, versions}
    else
      _ -> {:error, :unavailable}
    end
  end

  @doc "仅邮件授权不要求站内成员，但必须具备原角色及有效来源。"
  def email_visible(recipient, %{reasons: [{_, _, :email}]} = row) do
    with true <- Repo.in_transaction?() and NoticeFact.enabled?(%Comment{thread: :post}),
         %User{} = viewer <- Repo.get(User, recipient),
         {:ok, origins} <- origins(recipient, [row]) do
      current_access(viewer, origins)
    else
      _ -> {:error, :unavailable}
    end
  end

  defp current_access(viewer, origins) do
    with {:ok, scopes, versions} <- scopes(origins),
         {:ok, current} <- current_comments(origins, scopes, viewer),
         {:ok, mentions} <- mentions(origins),
         {:ok, ids} <- authorized(origins, current, mentions) do
      {:ok, ids, versions}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp origins(recipient, rows) do
    refs = Enum.map(rows, &elem(&1.occurrence, 1))
    scopes = Enum.map(rows, &elem(&1.scope, 1))
    registry = NoticeFact.registry!()

    sources =
      Repo.all(
        from(e in EventHub.Model.Event,
          where:
            e.type == "post_comment_noticed" and
              fragment("?->>'recipient_id' = ?", e.payload, ^Integer.to_string(recipient)) and
              fragment("?->>'occurrence_ref' = ANY(?)", e.payload, type(^refs, {:array, :string})) and
              fragment(
                "CAST(?->>'scope_ref' AS bigint) = ANY(?)",
                e.payload,
                type(^scopes, {:array, :integer})
              ),
          limit: 501
        )
      )

    grouped = Enum.group_by(sources, &{&1.payload["scope_ref"], &1.payload["occurrence_ref"]})

    if length(sources) == length(rows) do
      Enum.reduce_while(rows, {:ok, []}, fn row, {:ok, acc} ->
        key = {elem(row.scope, 1), elem(row.occurrence, 1)}

        with [record] <- grouped[key],
             {:ok, event} <- EventHub.verify_source(registry, record),
             true <- original?(row, event, recipient) do
          {:cont, {:ok, [{row, event} | acc]}}
        else
          _ -> {:halt, {:error, :invalid_source}}
        end
      end)
    else
      {:error, :invalid_source}
    end
  end

  defp original?(row, event, recipient) do
    data = event.payload

    type =
      if data.occurrence_ref == Integer.to_string(data.comment_id), do: "comment", else: "edit"

    row.occurrence == {type, data.occurrence_ref} and
      row.scope == {"binding", data.scope_ref} and data.recipient_id == recipient and
      actor_matches?(row, data) and
      event.meta.suboperation_ref == "#{data.scope_ref}:#{recipient}" and
      DateTime.compare(row.occurred_at, event.meta.occurred_at) == :eq and
      row.reasons != [] and Enum.all?(row.reasons, &valid_reason?(&1, data, type)) and
      valid_presentation?(row, data) and
      (source_thread(data) == :post or inline_mention?(row))
  end

  defp actor_matches?(%{reasons: [{_, _, :email}]}, _), do: true
  defp actor_matches?(row, data), do: row.actor_id == data.actor_id

  defp source_thread(%{source_thread: "doc"}), do: :doc
  defp source_thread(%{source_thread: "blog"}), do: :blog
  defp source_thread(%{source_thread: "changelog"}), do: :changelog
  defp source_thread(_), do: :post

  defp inline_mention?(%{reasons: [{"mention", _, :email}]}), do: true

  defp inline_mention?(%{shape: "single", stream: "mention", reasons: [{"mention", _, _}]}) do
    true
  end

  defp inline_mention?(_), do: false

  defp valid_reason?({"mention", ref, generation}, data, _) do
    ref == data[:relation_ref] and channel_matches?(generation, data)
  end

  defp valid_reason?({role, ref, generation}, data, "comment")
       when role in ["comment", "reply"] do
    data.role_recipient == data.recipient_id and role == data.role and
      ref == "comment:#{data.comment_id}" and channel_matches?(generation, data)
  end

  defp valid_reason?(_, _, _), do: false

  defp channel_matches?(:email, data) do
    is_integer(data[:generation]) and data.generation > 0 and is_boolean(data[:enabled])
  end

  defp channel_matches?(generation, data), do: generation == data[:generation]

  defp valid_presentation?(%{reasons: [{_, _, :email}]}, _), do: true

  defp valid_presentation?(%{shape: "single", stream: "mention", group: {nil, nil, nil}} = row, _) do
    Enum.any?(row.reasons, &(elem(&1, 0) == "mention"))
  end

  # 已从 Mention 回落的原 Single 沿用展示 ID 和阅读边界。
  defp valid_presentation?(
         %{shape: "single", stream: "notification", group: {nil, nil, nil}} = row,
         data
       ) do
    Enum.any?(row.reasons, &(elem(&1, 0) == data.role)) and
      not Enum.any?(row.reasons, &(elem(&1, 0) == "mention"))
  end

  defp valid_presentation?(%{shape: "group", stream: "notification"} = row, data) do
    target_type = if data.role == "reply", do: "comment", else: "article"

    row.group == {data.role, target_type, to_string(data.target_ref)} and
      Enum.any?(row.reasons, &(elem(&1, 0) == data.role))
  end

  defp valid_presentation?(_, _), do: false

  defp scopes(origins) do
    ids = Enum.uniq(Enum.map(origins, &elem(&1, 1).payload.scope_ref))

    rows =
      Repo.all(
        from(i in BindingInstance,
          join: c in Community,
          on: c.id == i.community_id and c.ref == i.community_ref,
          join: l in CommunityLifecycle,
          on: l.community_id == c.id,
          left_join: trash in ArticleBindingTrash,
          on: trash.binding_id == i.physical_binding_id,
          left_join: domain in "private_communities",
          prefix: "cms",
          on: domain.community_id == c.id,
          where: i.id in ^ids,
          select: {i, c, l.version, is_nil(trash.id) and is_nil(i.closed_at), domain.boundary}
        )
      )

    communities = Repo.preload(Enum.map(rows, &elem(&1, 1)), :dashboard) |> Map.new(&{&1.id, &1})
    scopes = Map.new(rows, fn {i, _, _, _, _} -> {i.id, i} end)
    versions = Map.new(rows, fn {_, c, version, _, _} -> {c.id, version} end)

    visibility = Map.new(rows, fn {i, _, _, open, _} -> {i.id, if(open, do: 1, else: 2)} end)

    boundaries = Map.new(rows, fn {i, _, _, _, boundary} -> {i.id, boundary} end)

    with true <- map_size(scopes) == length(ids),
         {:ok, :current} <- CMS.Articles.CoAuthors.Query.verify_community_versions(versions),
         true <-
           Enum.all?(origins, fn {_, event} ->
             data = event.payload
             instance = Map.fetch!(scopes, data.scope_ref)

             is_nil(boundaries[instance.id]) == is_nil(data[:private_boundary]) and
               instance.article_id == data.article_ref and
               instance.community_ref == data.community_ref and
               instance.physical_binding_id == data.physical_binding_id
           end) do
      proofs =
        Map.new(origins, fn {row, event} ->
          scope = scopes[event.payload.scope_ref]
          proof = %{to_string(scope.community_id) => versions[scope.community_id]}

          proof =
            if boundary = boundaries[scope.id] do
              Map.put(proof, "private:#{scope.community_id}", boundary)
            else
              proof
            end

          # 隐藏期间被 Gate 排除的成员也要保留原绑定状态，恢复时才能重建扫描。
          proof =
            if source_thread(event.payload) in [:post, :blog, :changelog] do
              Map.put(proof, "binding:#{scope.id}", visibility[scope.id])
            else
              proof
            end

          {row.notice_id, proof}
        end)

      {:ok, {scopes, communities}, proofs}
    else
      _ -> {:error, :invalid_scope}
    end
  end

  defp current_comments(origins, {scopes, communities}, viewer) do
    ids = Enum.map(origins, &elem(&1, 1).payload.comment_id)
    actor_ids = Enum.map(origins, &elem(&1, 1).payload.actor_id)

    actors =
      Repo.all(
        from(u in User,
          where: u.id in ^actor_ids and is_nil(u.interaction_detached_at),
          select: u.id
        )
      )
      |> MapSet.new()

    anchors = Enum.map(ids, &Jason.encode!([&1]))
    registry = NoticeFact.registry!()

    markers =
      Repo.all(
        from(e in EventHub.Model.Event,
          where: e.type == "post_comment_opened" and e.business_key in ^anchors
        )
      )
      |> Map.new(&{&1.payload["comment_id"], EventHub.verify_source(registry, &1)})

    targets =
      Repo.all(
        from(c in Comment,
          join: body in CommentBody,
          on: body.comment_id == c.id,
          join: article in Article,
          on: article.id == c.article_id,
          join: author in assoc(article, :author),
          left_join: reply in CommentReply,
          on: reply.comment_id == c.id,
          left_join: parent in Comment,
          on: parent.id == reply.reply_to_comment_id,
          where: c.id in ^ids,
          select: {c, body, author.user_id, parent}
        )
      )
      |> Map.new(fn {c, body, author, parent} -> {c.id, {c, body, author, parent}} end)

    with {:ok, visible} <- gates(origins, scopes, communities, viewer) do
      {:ok,
       %{
         scopes: scopes,
         markers: markers,
         targets: targets,
         visible: visible,
         actors: actors,
         detached: not is_nil(viewer.interaction_detached_at)
       }}
    end
  end

  defp gates(origins, scopes, communities, viewer) do
    origins
    |> Enum.group_by(fn {_, event} ->
      {scopes[event.payload.scope_ref].community_id, source_thread(event.payload)}
    end)
    |> Enum.reduce_while({:ok, MapSet.new()}, fn {{id, thread}, group}, {:ok, acc} ->
      context = Scope.Comment.for_thread(thread, community_id: id)

      keys =
        Enum.flat_map(group, fn {_, event} ->
          physical = scopes[event.payload.scope_ref].physical_binding_id
          Enum.map(target_ids(event.payload), &%{comment: &1, binding: physical})
        end)
        |> Enum.uniq()

      types = %{comment: :integer, binding: :integer}

      owner =
        if Enum.any?(group, fn {_, event} -> event.payload[:private_boundary] end) do
          Repo.get(User, communities[id].user_id)
        end

      with %Ecto.Query{} = query <- CMS.Gate.scope(Comment, viewer, :read, context),
           %Ecto.Query{} = public <- CMS.Gate.scope(Comment, owner, :read, context) do
        public =
          if owner do
            from(c in public,
              where:
                not exists(
                  from(b in CMS.Model.CommentReviewBlock,
                    where:
                      b.comment_id == parent_as(:gate_comment_lifecycle).comment_id and
                        is_nil(b.resolved_at)
                  )
                )
            )
          else
            public
          end

        query =
          if thread in [:doc, :blog, :changelog] do
            where(query, [gate_comment_lifecycle: life], life.state == :visible)
          else
            query
          end

        rows =
          if CMS.Communities.Enable.allow_thread(communities[id], thread) == {:ok, thread} do
            Repo.all(
              from([c, gate_comment_binding: binding] in query,
                join: key in values(keys, types),
                on: key.comment == c.id and key.binding == binding.id,
                where: c.id in subquery(from(p in public, select: p.id)),
                select: c.id
              )
            )
          else
            []
          end

        {:cont, {:ok, Enum.reduce(rows, acc, &MapSet.put(&2, {id, &1}))}}
      else
        _ -> {:halt, {:error, :invalid_scope}}
      end
    end)
  end

  defp target_ids(%{source_thread: thread} = data) when thread in ["doc", "blog", "changelog"] do
    [data.comment_id]
  end

  defp target_ids(%{role: "reply"} = data), do: [data.comment_id, data.target_ref]
  defp target_ids(data), do: [data.comment_id]

  defp mentions(origins) do
    refs = for {_, event} <- origins, ref = event.payload[:relation_ref], do: ref

    receipts =
      Repo.all(from(r in Receipt, where: r.instance_id in ^refs and r.scope_type == :binding))

    live =
      Repo.all(
        from(r in Relation,
          join: b in CommentBody,
          on: b.comment_id == r.source_comment_id and b.version == r.comment_version,
          where: r.id in ^refs and r.reference_type == :inline_mention,
          select: {r.id, r.source_binding_ref, r.source_comment_id, r.target_user_id}
        )
      )

    {:ok, {Map.new(receipts, &{{&1.instance_id, &1.scope_ref}, &1}), MapSet.new(live)}}
  end

  defp authorized(origins, current, mentions) do
    Enum.reduce_while(origins, {:ok, MapSet.new()}, fn {row, event}, {:ok, acc} ->
      data = event.payload
      scope = current.scopes[data.scope_ref]

      with {:ok, marker} <- current.markers[data.comment_id],
           true <- marker_valid?(event, marker),
           {:ok, allowed} <- mention_allowed?(row, event, mentions) do
        if allowed and membership?(scope, data) and not current.detached and
             MapSet.member?(current.actors, data.actor_id) and
             is_nil(scope.closed_at) and
             Enum.all?(
               target_ids(data),
               &MapSet.member?(current.visible, {scope.community_id, &1})
             ) and
             target_valid?(data, current.targets[data.comment_id]) do
          {:cont, {:ok, MapSet.put(acc, row.notice_id)}}
        else
          {:cont, {:ok, acc}}
        end
      else
        _ -> {:halt, {:error, :invalid_source}}
      end
    end)
  end

  defp membership?(scope, %{private_boundary: boundary, private_member_id: id} = data) do
    CMS.Communities.PrivateMembers.verify(scope.community_id, data.recipient_id, boundary, id) ==
      {:ok, :eligible}
  end

  defp membership?(_, _), do: true

  defp marker_valid?(event, marker) do
    data = event.payload
    anchor = marker.payload
    fields = [:comment_id, :scope_ref, :article_ref, :actor_id, :physical_binding_id]

    source_thread(data) == source_thread(anchor) and
      Map.take(data, fields) == Map.take(anchor, fields) and
      if data.occurrence_ref == Integer.to_string(data.comment_id) do
        marker.meta.operation_ref == event.meta.operation_ref and
          marker.meta.occurred_at == event.meta.occurred_at and
          anchor.selection_ref == data.selection_ref and anchor.body_hash == data.body_hash
      else
        anchor.selection_ref < data.selection_ref and
          DateTime.compare(marker.meta.occurred_at, event.meta.occurred_at) != :gt
      end
  end

  defp target_valid?(data, {comment, body, author, parent}) do
    comment.thread == source_thread(data) and comment.article_id == data.article_ref and
      comment.author_id == data.actor_id and body.version >= data.selection_ref and
      (body.version > data.selection_ref or body.body_hash == data.body_hash) and
      (source_thread(data) != :post or role_valid?(data, comment, author, parent))
  end

  defp target_valid?(_, _), do: false

  defp role_valid?(%{role: "comment"} = data, comment, author, _) do
    is_nil(comment.root_comment_id) and author == data.role_recipient
  end

  defp role_valid?(%{role: "reply"} = data, comment, _, %Comment{} = parent) do
    comment.reply_to_comment_id == parent.id and parent.id == data.target_ref and
      parent.article_id == data.article_ref and parent.author_id == data.role_recipient
  end

  defp role_valid?(_, _, _, _), do: false

  defp mention_allowed?(%{reasons: [{role, _, :email}]}, _, _)
       when role in ["reply", "comment"] do
    {:ok, true}
  end

  defp mention_allowed?(%{stream: "notification"}, _, _), do: {:ok, true}

  defp mention_allowed?(_, event, {receipts, live}) do
    data = event.payload
    ref = data.relation_ref

    with %Receipt{} = receipt <- receipts[{ref, data.scope_ref}],
         true <-
           receipt.recipient_id == data.recipient_id and receipt.source_type == :comment and
             receipt.source_ref == Integer.to_string(data.comment_id) and
             receipt.occurrence_type ==
               if(data.occurrence_ref == Integer.to_string(data.comment_id),
                 do: :comment,
                 else: :edit
               ) and
             receipt.occurrence_ref == data.occurrence_ref and
             receipt.selection_ref == Integer.to_string(data.selection_ref) and
             DateTime.compare(receipt.occurred_at, event.meta.occurred_at) == :eq do
      cond do
        receipt.revoked_at || receipt.withdrawn_at ->
          {:ok, false}

        MapSet.member?(live, {ref, data.scope_ref, data.comment_id, data.recipient_id}) ->
          {:ok, true}

        true ->
          {:error, :invalid_source}
      end
    else
      _ -> {:error, :invalid_source}
    end
  end
end
