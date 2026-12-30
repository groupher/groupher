defmodule GroupherServer.CMS.Mentions.Query do
  @moduledoc """
  在正文事务内复核原绑定和已选版本，批量确认引用目标。

      正文或社区焦点 -> Query -> 目标确认 / Visibility
  """

  import Ecto.Query

  alias __MODULE__.Visibility
  alias GroupherServer.{CMS, Repo}
  alias CMS.Articles.BindingInstances
  alias CMS.ArtimentMentions.Capture
  alias CMS.Model.{Article, ArticleBinding, ArticlePublic, Author, Comment, CommentBody}
  alias CMS.Model.Mentions.{Receipt, Relation}
  alias Helper.ORM.Pagi.CursorCodec

  @order %{"fields" => ["first_seen_at", "id"], "direction" => "desc"}
  @batch 20

  @doc "按请求社区和焦点分页，跨页重验两端权限。"
  def page(community, direction, focus, opts) when is_binary(community) and is_list(opts) do
    first = Keyword.get(opts, :first, @batch)

    with true <- first in 1..@batch,
         {:ok, query} <- focus_query(direction, focus),
         {:ok, owner} <- CMS.FrontDesk.community(community) do
      Repo.transact_result(fn ->
        with {:ok, nodes} <- Visibility.resolve(owner, [focus]),
             true <- Map.has_key?(nodes, focus),
             binding = cursor_binding(owner.id, direction, focus),
             {:ok, position} <- decode(binding, Keyword.get(opts, :after)) do
          with {:ok, page} <- scan(query, owner, first, binding, position, []) do
            {:ok, Map.put(page, :focus, Map.fetch!(nodes, focus).public)}
          end
        else
          false -> {:error, :mention_focus_unavailable}
          {:error, _} = error -> error
        end
      end)
    else
      false -> {:error, :invalid_mention_page}
      {:error, _} = error -> error
    end
  end

  def page(_, _, _, _), do: {:error, :invalid_mention_page}

  @doc "按父资源公开编号查找有可见关系的评论，跨页按评论编号去重。"
  def comments(community, {:article, id} = focus, opts) do
    first = Keyword.get(opts, :first, @batch)

    with true <- first in 1..@batch,
         {:ok, owner} <- CMS.FrontDesk.community(community) do
      Repo.transact_result(fn ->
        with {:ok, nodes} <- Visibility.resolve(owner, [focus]),
             true <- Map.has_key?(nodes, focus),
             binding = cursor_binding(owner.id, :comments, focus),
             {:ok, position} <- comment_position(binding, Keyword.get(opts, :after)) do
          parent = {id, Map.fetch!(nodes, focus).public.inner_id}
          comment_scan(owner, parent, first, binding, position, [])
        else
          false -> {:error, :mention_focus_unavailable}
          {:error, _} = error -> error
        end
      end)
    else
      false -> {:error, :invalid_mention_page}
      {:error, _} = error -> error
    end
  end

  def comments(_, _, _), do: {:error, :invalid_mention_focus}

  defp comment_position(_, nil), do: {:ok, 0}

  defp comment_position(binding, token) do
    with {:ok, %{cursor: cursor}} <- CursorCodec.decode(token, Map.to_list(binding)),
         {number, ""} when number > 0 <- Integer.parse(cursor) do
      {:ok, number}
    else
      _ -> {:error, :invalid_mention_cursor}
    end
  end

  defp comment_scan(
         owner,
         {article_id, article_inner} = parent,
         first,
         binding,
         position,
         entries
       ) do
    candidates =
      from(c in Comment,
        as: :candidate,
        where: c.article_id == ^article_id and c.inner_id > ^position,
        where:
          exists(
            from(r in Relation,
              where:
                r.source_comment_id == parent_as(:candidate).id or
                  r.target_comment_id == parent_as(:candidate).id
            )
          ),
        order_by: c.inner_id,
        limit: @batch,
        select: {c.id, c.inner_id}
      )
      |> Repo.all()

    with {:ok, visible} <- visible_comments(owner, candidates, article_inner) do
      page = entries ++ visible

      cond do
        length(page) > first ->
          selected = Enum.take(page, first)
          last = List.last(selected)
          cursor = Map.put(binding, :cursor, Integer.to_string(last.inner_id))

          with {:ok, token} <- CursorCodec.encode(cursor) do
            {:ok, %{entries: selected, next_cursor: token}}
          end

        length(candidates) < @batch ->
          {:ok, %{entries: page, next_cursor: nil}}

        true ->
          {_, last} = List.last(candidates)
          comment_scan(owner, parent, first, binding, last, page)
      end
    end
  end

  defp visible_comments(_, [], _), do: {:ok, []}

  defp visible_comments(owner, candidates, article_inner) do
    ids = Enum.map(candidates, &elem(&1, 0))

    rows =
      from(r in Relation,
        where: r.source_comment_id in ^ids or r.target_comment_id in ^ids
      )
      |> Repo.all()

    with {:ok, visible} <- Visibility.entries(owner, rows) do
      nodes =
        for edge <- visible,
            node <- [edge.source, edge.target],
            node.type == :comment,
            into: %{} do
          {{node.article_inner_id, node.inner_id}, node}
        end

      visible =
        for {_, number} <- candidates,
            node = Map.get(nodes, {article_inner, number}),
            not is_nil(node),
            do: node

      {:ok, visible}
    end
  end

  defp focus_query(direction, {:article, id}) when is_binary(id) and byte_size(id) == 36 do
    case Ecto.UUID.cast(id) do
      {:ok, ^id} ->
        focus_edges(direction, id, :source_article_id, :target_article_id)

      _ ->
        {:error, :invalid_mention_focus}
    end
  end

  defp focus_query(direction, {:comment, id}) when is_integer(id) and id > 0 do
    focus_edges(direction, id, :source_comment_id, :target_comment_id)
  end

  defp focus_query(:incoming, {:user, id}) when is_integer(id) and id > 0 do
    {:ok, from(row in Relation, where: row.target_user_id == ^id)}
  end

  defp focus_query(_, _), do: {:error, :invalid_mention_focus}

  defp focus_edges(:graph, id, source, target) do
    query =
      from(row in Relation,
        where: field(row, ^source) == ^id or field(row, ^target) == ^id,
        where: not is_nil(row.target_article_id) or not is_nil(row.target_comment_id)
      )

    {:ok, query}
  end

  defp focus_edges(direction, id, source, target) when direction in [:incoming, :outgoing] do
    field = if direction == :outgoing, do: source, else: target
    {:ok, from(row in Relation, where: field(row, ^field) == ^id)}
  end

  defp focus_edges(_, _, _, _), do: {:error, :invalid_mention_focus}

  defp scan(query, owner, first, binding, position, entries) do
    rows =
      query
      |> after_position(position)
      |> order_by([row], desc: row.first_seen_at, desc: row.id)
      |> limit(@batch)
      |> Repo.all()

    with {:ok, visible} <- Visibility.entries(owner, rows) do
      page = entries ++ visible

      cond do
        length(page) > first ->
          selected = Enum.take(page, first)
          last = List.last(selected)

          with {:ok, cursor} <- encode(binding, last) do
            {:ok, %{entries: selected, next_cursor: cursor}}
          end

        length(rows) < @batch ->
          {:ok, %{entries: page, next_cursor: nil}}

        true ->
          last = List.last(rows)
          scan(query, owner, first, binding, {last.first_seen_at, last.id}, page)
      end
    end
  end

  defp after_position(query, nil), do: query

  defp after_position(query, {time, id}) do
    where(
      query,
      [row],
      row.first_seen_at < ^time or (row.first_seen_at == ^time and row.id < ^id)
    )
  end

  defp cursor_binding(community_id, direction, focus) do
    fingerprint =
      {community_id, direction, focus}
      |> :erlang.term_to_binary([:deterministic])
      |> then(&:crypto.hash(:sha256, &1))
      |> Base.url_encode64(padding: false)

    order =
      if direction == :comments,
        do: %{"fields" => ["inner_id"], "direction" => "asc"},
        else: @order

    %{surface: "cms:mentions", order: order, fingerprint: fingerprint}
  end

  defp encode(binding, row) do
    cursor = Jason.encode!([DateTime.to_unix(row.first_seen_at), row.id])
    CursorCodec.encode(Map.put(binding, :cursor, cursor))
  end

  defp decode(_, nil), do: {:ok, nil}

  defp decode(binding, token) do
    with {:ok, %{cursor: cursor}} <- CursorCodec.decode(token, Map.to_list(binding)),
         {:ok, [seconds, id]} <- Jason.decode(cursor),
         true <- is_integer(seconds) and is_binary(id) and byte_size(id) == 36,
         {:ok, time} <- DateTime.from_unix(seconds),
         {:ok, ^id} <- Ecto.UUID.cast(id) do
      {:ok, {time, id}}
    else
      _ -> {:error, :invalid_mention_cursor}
    end
  end

  @doc "只接受当前处于活动期的原绑定实例。"
  def lock_docs([]), do: {:ok, %{}, %{}}

  def lock_docs(selections) do
    ids = Enum.map(selections, fn {selection, _} -> selection.source.article_id end)
    bindings = Enum.map(selections, fn {selection, _} -> selection.binding_id end)

    sources =
      Repo.all(
        from(a in Article,
          join: p in ArticlePublic,
          on: p.article_id == a.id,
          join: b in ArticleBinding,
          on: b.article_id == a.id,
          join: author in Author,
          on: author.id == a.author_id,
          where: a.thread == :doc and a.id in ^ids and b.id in ^bindings,
          order_by: a.id,
          lock: "FOR UPDATE OF a0",
          select:
            {a.id,
             %{
               author_id: author.user_id,
               community_id: b.community_id,
               binding_id: b.id,
               snapshot_id: p.snapshot_id
             }}
        )
      )
      |> Map.new()

    if Enum.all?(selections, fn {selection, _} ->
         {_, id, scope, snapshot} = selection.selection_key

         match?(
           %{binding_id: binding, snapshot_id: ^snapshot} when binding == scope.binding_id,
           sources[id]
         )
       end) do
      prior =
        Repo.all(from(r in Relation, where: r.source_article_id in ^ids))
        |> Enum.group_by(& &1.source_article_id)

      {:ok, sources, prior}
    else
      {:error, :stale_mention_selection}
    end
  end

  def active_scope(%ArticleBinding{} = binding) do
    with {:ok, [instance]} <- BindingInstances.resolve_active_scopes_in_transaction([binding]) do
      {:ok, %{binding: binding, instance_id: instance.id}}
    end
  end

  def lock_selection(
        {_, _, %{binding_id: id, community_id: community, instance_id: instance}, _} = key
      )
      when is_integer(id) and id > 0 and is_integer(instance) and instance > 0 do
    with %ArticleBinding{community_id: ^community} = binding <- Repo.get(ArticleBinding, id),
         {:ok, %{instance_id: ^instance}} <- active_scope(binding) do
      lock_current(key)
    else
      {:error, _} = error -> error
      _ -> {:error, :stale_mention_selection}
    end
  end

  def lock_selection(_), do: {:error, :invalid_mention_selection}

  defp lock_current(
         {:comment, id, %{binding_id: binding_id, community_id: community, instance_id: instance},
          version}
       )
       when is_integer(instance) and instance > 0 do
    query =
      from(comment in Comment,
        join: body in CommentBody,
        on: body.comment_id == comment.id,
        join: binding in ArticleBinding,
        on: binding.article_id == comment.article_id and binding.thread == comment.thread,
        where:
          comment.id == ^id and binding.id == ^binding_id and binding.community_id == ^community and
            body.version == ^version,
        lock: "FOR UPDATE OF c0",
        select: %{
          author_id: comment.author_id,
          community_id: binding.community_id,
          parent_id: comment.article_id,
          body_hash: body.body_hash
        }
      )

    case Repo.one(query) do
      nil -> {:error, :stale_mention_selection}
      source -> {:ok, source}
    end
  end

  defp lock_current(
         {thread, id, %{binding_id: binding_id, community_id: community, instance_id: instance},
          snapshot_id}
       )
       when thread in [:post, :blog, :changelog, :doc, :ticket] and is_integer(instance) and
              instance > 0 do
    query =
      from(article in Article,
        join: public in ArticlePublic,
        on: public.article_id == article.id,
        join: binding in ArticleBinding,
        on: binding.article_id == article.id,
        join: author in Author,
        on: author.id == article.author_id,
        where:
          article.id == ^id and article.thread == ^thread and binding.id == ^binding_id and
            binding.community_id == ^community and
            public.snapshot_id == ^snapshot_id,
        lock: "FOR UPDATE OF a0",
        select: %{author_id: author.user_id, community_id: binding.community_id}
      )

    case Repo.one(query) do
      nil -> {:error, :stale_mention_selection}
      source -> {:ok, source}
    end
  end

  defp lock_current(_), do: {:error, :invalid_mention_selection}

  def current({:comment, id, %{instance_id: binding_id}, _}) do
    rows =
      from(edge in Relation,
        where: edge.source_comment_id == ^id and edge.source_binding_ref == ^binding_id
      )
      |> Repo.all()

    {:ok, rows}
  end

  def current({_thread, id, %{instance_id: binding_id}, _}) do
    rows =
      from(edge in Relation,
        where:
          edge.source_article_id == ^id and
            (is_nil(edge.source_binding_ref) or edge.source_binding_ref == ^binding_id)
      )
      |> Repo.all()

    {:ok, rows}
  end

  @doc "同一原发生与收件人的凭据按实例返回，缺失不能推断终局。"
  def publication_mention_receipts(pairs) when is_list(pairs) and length(pairs) <= 500 do
    keys =
      Map.new(pairs, fn {%CMS.Model.PostPublication{} = fact, id} ->
        {{fact.occurrence_ref, fact.scope_ref, id}, fact}
      end)

    refs = Enum.map(pairs, fn {fact, _} -> fact.occurrence_ref end)
    recipients = Enum.map(pairs, &elem(&1, 1))

    with {:ok, verified} <- CMS.Articles.PostPublications.verify(refs),
         true <-
           Enum.all?(keys, fn {{ref, _, recipient}, fact} ->
             is_integer(recipient) and recipient > 0 and
               match?(%{fact: ^fact, status: status} when status != :unverified, verified[ref])
           end) do
      rows =
        Repo.all(
          from(r in Receipt,
            where:
              r.occurrence_type == :publication and r.scope_type == :binding and
                r.occurrence_ref in ^refs and r.recipient_id in ^recipients,
            order_by: [asc: r.instance_id]
          )
        )

      groups = Enum.group_by(rows, &{&1.occurrence_ref, &1.scope_ref, &1.recipient_id})
      result = Map.new(keys, fn {key, _} -> {key, Map.get(groups, key, [])} end)

      if Enum.all?(result, fn {key, receipts} ->
           fact = keys[key]

           Enum.all?(receipts, fn r ->
             r.source_type == :post and r.source_ref == fact.target_ref and
               r.selection_ref == fact.selection_ref and r.occurred_at == fact.occurred_at
           end)
         end) do
        {:ok, result}
      else
        {:error, :inconsistent_direct_source}
      end
    else
      false -> {:error, :inconsistent_direct_source}
      {:error, _} = error -> error
    end
  end

  def receipts([]), do: {:ok, []}

  def receipts(ids) do
    {:ok, Repo.all(from(receipt in Receipt, where: receipt.instance_id in ^ids))}
  end

  def targets(selection, source \\ nil, mode \\ :direct)
  def targets(%{written_references: []}, _, _), do: {:ok, []}

  def targets(
        %{written_references: written, community_id: community_id} = selection,
        source,
        mode
      ) do
    viewer = CMS.Mentions.SubscriptionSource.private_viewer(selection, source, mode)

    with {:ok, confirmed} <- Capture.target_mentions(written, community_id, viewer),
         true <- length(confirmed) == length(written),
         {:ok, bindings} <- target_bindings(written, confirmed) do
      Enum.reduce_while(Enum.zip(written, confirmed), {:ok, []}, fn
        {candidate, target}, {:ok, rows} ->
          case target_identity(candidate, target, bindings) do
            {:ok, identity} ->
              position = %{
                "block_id" => candidate.occurrence.block_id,
                "path" => candidate.occurrence.path
              }

              identity = Map.put(identity, :reference_type, candidate.occurrence.mention_case)
              {:cont, {:ok, [{identity, position} | rows]}}

            {:error, _} = error ->
              {:halt, error}
          end
      end)
      |> case do
        {:ok, rows} -> {:ok, Enum.reverse(rows)}
        {:error, _} = error -> error
      end
    else
      false -> {:error, :unconfirmed_mention_target}
      {:error, _} = error -> error
    end
  end

  defp target_bindings(written, confirmed) do
    pairs =
      Enum.zip(written, confirmed)
      |> Enum.flat_map(fn
        {_, %{parent_article: %{id: id, community_id: community}}} ->
          [{id, community}]

        {%{value: {:article_path, _, _}}, %{artiment: %{id: id, community_id: community}}} ->
          [{id, community}]

        _ ->
          []
      end)
      |> MapSet.new()

    case MapSet.size(pairs) do
      0 -> {:ok, %{}}
      _ -> active_targets(pairs)
    end
  end

  defp active_targets(pairs) do
    ids = Enum.map(pairs, &elem(&1, 0))

    bindings =
      from(binding in ArticleBinding, where: binding.article_id in ^ids)
      |> Repo.all()
      |> Enum.filter(&MapSet.member?(pairs, {&1.article_id, &1.community_id}))

    with {:ok, instances} <- BindingInstances.resolve_active_scopes_in_transaction(bindings) do
      {:ok, Map.new(instances, &{{&1.article_id, &1.community_id}, &1.id})}
    end
  end

  defp target_identity(_, %{mentioned_type: :user, mentioned_id: id}, _) do
    {:ok, %{target_user_id: id}}
  end

  defp target_identity(_, %{mentioned_type: :url, mentioned_url: url}, _) do
    {:ok, %{normalized_url: url}}
  end

  defp target_identity(
         _,
         %{mentioned_type: :comment, mentioned_id: id, parent_article: parent},
         bindings
       ) do
    case Map.fetch(bindings, {parent.id, parent.community_id}) do
      {:ok, binding} ->
        {:ok, %{target_comment_id: id, target_parent_id: parent.id, target_binding_ref: binding}}

      :error ->
        {:error, :unconfirmed_mention_binding}
    end
  end

  defp target_identity(%{value: {:article_path, _, _}}, %{artiment: article}, bindings) do
    case Map.fetch(bindings, {article.id, article.community_id}) do
      {:ok, binding} -> {:ok, %{target_article_id: article.id, target_binding_ref: binding}}
      :error -> {:error, :unconfirmed_mention_binding}
    end
  end

  defp target_identity(_, %{mentioned_id: id}, _) when is_binary(id) do
    {:ok, %{target_article_id: id}}
  end
end
