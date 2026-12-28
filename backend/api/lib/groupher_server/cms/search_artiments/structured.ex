defmodule GroupherServer.CMS.SearchArtiments.Structured do
  @moduledoc """
  只执行单类型、单线程的结构条件。绑定和权限先于字段、排序和限量。

      Gate -> 当前绑定 -> 统计就绪 -> QueryBuilder -> Pagi 或建议
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Repo, Search}
  alias Accounts.Model.User
  alias GroupherServer.EventHub.Model.Event
  alias CMS.Articles.Pagination
  alias CMS.Communities.Enable
  alias CMS.Gate.Context.Scope.Comment, as: CommentContext
  alias CMS.Interactions.Model.{ReactionStats, StatsPublicationFence}
  alias CMS.SearchArtiments.Excerpts

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticleBody,
    ArticleEvent,
    ArticleSnapshot,
    SearchRevisionStep,
    ArticleLifecycle,
    ArticlePublic,
    ArticlePublicBody,
    ArticleStats,
    ArticleBindingTag,
    BindingInstance,
    Community,
    CommunityTag,
    Comment
  }

  @threads [:post, :blog, :changelog, :doc]
  @fields %{
    type: %{type: :enum, values: [:article, :comment], nullable: false, ops: [:eq, :in]},
    thread: %{type: :enum, values: @threads, nullable: false, ops: [:eq, :in]},
    state: %{
      type: :enum,
      values: [:published, :archived, :visible],
      nullable: false,
      ops: [:eq, :in]
    },
    title: %{type: :text, nullable: false, ops: [:prefix, :contains]},
    tag: %{type: :reference, value_type: :string, nullable: false, ops: [:eq, :in]},
    upvotes: %{type: :integer, nullable: false, ops: [:eq, :gt, :gte, :lt, :lte]},
    inserted_at: %{type: :utc_datetime, nullable: false, ops: [:within, :gte, :lt]}
  }
  @specification %{
    resource: :artiment,
    dimensions: [:type, :thread],
    fields: @fields,
    structured_only: true,
    suggest: true,
    modes: [:cursor, :offset],
    keywords: [],
    sorts: [id: :desc],
    default_sort: {:id, :desc},
    order_fields: [:id, :binding_id]
  }
  @common [:type, :thread, :state]
  @article @common ++ [:title, :tag, :upvotes]
  @comment @common ++ [:inserted_at]

  # 仅显式登记的永久下线记录可终止既有条件。缺少记录时保留未知状态。
  @direct_status %{
    type: :available,
    thread: :available,
    state: :available,
    title: :available,
    tag: :available,
    upvotes: :not_admitted,
    inserted_at: :not_admitted
  }
  @direct_keys for {field, :available} <- @direct_status, do: field

  @doc "Post 直接匹配字段的权威状态，包含尚未准入的已知字段。"
  def direct_match_statuses, do: @direct_status

  @doc "只开放已可同键复核的权威 Post 条件。"
  def direct_match_fields, do: Map.take(@fields, @direct_keys)

  @doc "结构检索独立于索引接管。"
  def specification, do: @specification

  @doc "按照社区模块开放真实支持的类型与字段。"
  def scopes(communities) do
    for {ref, enable} <- communities,
        thread <- @threads,
        match?({:ok, _}, Enable.thread?(%{dashboard: %{enable: enable}}, thread)),
        {type, fields} <- [article: @article, comment: @comment] do
      allowed = Map.new(fields, fn key -> {key, @fields[key].ops} end)

      %{
        community: ref,
        selectors: %{type: type, thread: thread},
        fields: allowed,
        sorts: @specification.sorts
      }
    end
  end

  @doc "拒绝混合来源，按复合键保留双绑定。"
  def run(%{text: "", scopes: scopes} = query, %Search.Ctx{purpose: :global_search} = ctx, paging) do
    refs = Enum.map(scopes, & &1.community)

    with true <- refs -- ctx.communities == [],
         [%{type: type, thread: thread}] <- Enum.uniq(Enum.map(scopes, & &1.selectors)),
         {:ok, base, spec} <- source(type, thread, refs, query.filter) do
      Search.direct(base, query, ctx, paging, spec)
    else
      {:error, _} = error -> error
      _ -> {:error, :capability_unavailable}
    end
  end

  def run(_, _, _), do: {:error, :capability_unavailable}

  @doc "在候选范围内批量重取当前公开选版；旧选版不返回任何内容。"
  def confirm_search_articles(
        query,
        %Search.Ctx{purpose: :global_search, actor: actor} = ctx,
        candidates
      )
      when (is_integer(actor) or is_nil(actor)) and is_list(candidates) and
             length(candidates) <= 128 do
    query.scopes
    |> Enum.filter(&(&1.selectors.type == :article and &1.community in ctx.communities))
    |> Enum.group_by(& &1.selectors.thread, & &1.community)
    |> Enum.reduce_while({:ok, []}, fn {thread, refs}, {:ok, acc} ->
      case confirm_articles(thread, refs, query, ctx, candidates) do
        {:ok, hits} -> {:cont, {:ok, hits ++ acc}}
        error -> {:halt, error}
      end
    end)
  rescue
    _ in [Postgrex.Error, DBConnection.ConnectionError] -> {:error, :source_unavailable}
  end

  def confirm_search_articles(_, _, _), do: {:error, :capability_unavailable}

  @doc "在一个 SQL 快照内确认 Post 的原绑定、权限和实际匹配输入。"
  def match_post_conditions(
        %{article_id: id, scope_ref: scope, community_ref: community, snapshot_id: wanted} =
          resource,
        conditions,
        %Search.Ctx{
          entry: :match,
          purpose: :subscription_match,
          actor: actor,
          communities: [community]
        } = ctx
      )
      when is_integer(actor) and actor > 0 do
    tags =
      from(link in ArticleBindingTag,
        join: tag in CommunityTag,
        on: tag.id == link.tag_id,
        where: link.article_binding_id == parent_as(:article_binding).id,
        select: fragment("jsonb_agg(jsonb_build_array(?, ?))", tag.id, tag.slug)
      )

    previous =
      from(e in ArticleEvent,
        where: e.article_id == ^id and e.after_snapshot_id == ^wanted and e.type == :publish,
        select: 1
      )

    with {:ok, base, spec} <- article_source(:post, [community], nil, nil, reader(actor)),
         query =
           from(
             [article: a, article_binding: b, instance: i, lifecycle: l, dashboard: d] in instance_source(
               base
             ),
             where: a.id == ^id and i.id == ^scope,
             select_merge: %{
               enable: d.enable,
               state: l.state,
               lifecycle_version: l.version,
               tags: subquery(tags),
               previously_public: exists(subquery(previous))
             }
           ),
         {:ok, {query, fields}} <- topic_source(query, spec.fields, resource, actor),
         {:ok, query} <-
           Search.project_conditions(
             query,
             conditions,
             Map.take(fields, Map.keys(direct_match_fields())),
             ctx
           ) do
      case Repo.one(query) do
        nil -> {:ok, :inaccessible}
        row -> match_visible_post(row, conditions)
      end
    else
      {:error, :private_membership_unverified} -> {:ok, :inaccessible}
      error -> error
    end
  rescue
    _ in [Postgrex.Error, DBConnection.ConnectionError] -> {:error, :source_unavailable}
  end

  def match_post_conditions(_, _, _), do: {:error, :capability_unavailable}

  defp topic_source(
         query,
         fields,
         %{
           private_boundary: boundary,
           community_id: site,
           member_id: member,
           article_revision: revision,
           binding_revision: binding,
           resource_revision: revision
         } = resource,
         actor
       )
       when is_integer(boundary) and boundary > 0 and is_integer(site) and site > 0 and
              is_integer(member) and member > 0 and is_integer(revision) and revision > 0 and
              is_integer(binding) and binding > 0 do
    with {:ok, :eligible} <- CMS.Communities.PrivateMembers.verify(site, actor, boundary, member) do
      selection_proof = %{
        "target_ref" => resource.article_id,
        "selection_ref" => resource.snapshot_id,
        "scope_ref" => resource.scope_ref,
        "community_ref" => resource.community_ref,
        "private_boundary" => boundary,
        "article_revision" => revision,
        "binding_revision" => binding,
        "resource_revision" => revision
      }

      query =
        from([article: a, instance: i, community: c] in query,
          join: step in SearchRevisionStep,
          on:
            step.target_type == :article and step.target_ref == ^resource.article_id and
              step.article_id == a.id and step.thread == :post and step.state == :live and
              step.revision == ^revision and step.snapshot_id == ^resource.snapshot_id,
          join: selection in ArticleEvent,
          on:
            selection.article_id == a.id and selection.operation_ref == step.operation_ref and
              selection.type == :publish and selection.after_snapshot_id == step.snapshot_id,
          join: event in Event,
          on:
            event.type == "subs_post_topic_selection" and event.payload_version == 1 and
              event.operation_ref == selection.operation_ref and
              event.suboperation_ref == ^Integer.to_string(resource.scope_ref) and
              fragment("? @> ?", event.payload, type(^selection_proof, :map)),
          join: bound in SearchRevisionStep,
          on:
            bound.target_type == :binding and bound.scope_ref == i.id and bound.article_id == a.id and
              bound.thread == :post and bound.state == :live and bound.revision == ^binding,
          join: snapshot in ArticleSnapshot,
          as: :topic_snapshot,
          on: snapshot.article_id == a.id and snapshot.id == step.snapshot_id,
          join: body in ArticleBody,
          on: body.article_id == a.id and body.id == snapshot.body_id,
          where: c.id == ^site,
          select_merge: %{private_snapshot: %{title: snapshot.title, body: body.plain_text}}
        )

      fields = Map.put(fields, :title, source_field(:title, {:field, :topic_snapshot, :title}))
      {:ok, {query, fields}}
    end
  end

  defp topic_source(query, fields, resource, _actor) do
    if is_nil(Map.get(resource, :private_boundary)) and is_nil(Map.get(resource, :member_id)) do
      public = Pagination.public_binding_ids(:post, nil)
      {:ok, {where(query, [article_binding: b], b.id in subquery(public)), fields}}
    else
      {:error, :private_membership_unverified}
    end
  end

  defp match_visible_post(row, conditions) do
    if match?({:ok, _}, Enable.thread?(%{dashboard: %{enable: row.enable}}, :post)) do
      facts =
        Map.take(row, [
          :snapshot_id,
          :state,
          :lifecycle_version,
          :tags,
          :previously_public,
          :private_snapshot
        ])

      {:ok, {facts, Map.take(row, Enum.map(conditions, &elem(&1, 0)))}}
    else
      {:ok, :inaccessible}
    end
  end

  defp confirm_articles(thread, refs, %{filter: filter, text: text}, ctx, candidates) do
    revisions =
      for %{key: {:article, ^thread, id, scope}, revision: snapshot} <- candidates,
          into: %{},
          do: {{id, scope}, snapshot}

    if map_size(revisions) == 0 do
      {:ok, []}
    else
      matches =
        Enum.reduce(revisions, dynamic(false), fn {{id, scope}, snapshot}, acc ->
          dynamic(
            [article: a, instance: i, head: p],
            ^acc or (a.id == ^id and i.id == ^scope and p.snapshot_id == ^snapshot)
          )
        end)

      with {:ok, query, spec} <- article_source(thread, refs, filter, matches, reader(ctx.actor)),
           {:ok, query} <- Search.filter_authorized(query, filter, spec.fields, ctx) do
        rows =
          Repo.all(
            from([article: a, head: p, instance: i, dashboard: d, community: c] in query,
              left_join: body in ArticlePublicBody,
              on: body.article_id == a.id and body.snapshot_id == p.snapshot_id,
              select_merge: %{
                scope_ref: i.id,
                enable: d.enable,
                community_slug: c.slug,
                current_text: fragment("left(?, ?)", body.plain_text, ^Excerpts.source_size())
              }
            )
          )

        hits =
          for row <- rows,
              match?({:ok, _}, Enable.thread?(%{dashboard: %{enable: row.enable}}, thread)) do
            path = %{community: row.community_slug, thread: thread, inner_id: row.inner_id}

            row
            |> Map.drop([:enable, :community_slug])
            |> Map.put(:path, path)
            |> Map.put(:key, {:article, thread, row.id, row.scope_ref})
          end

        if Enum.any?(hits, &(is_nil(&1.upvotes_count) or is_nil(&1.current_text))) do
          {:error, :source_unavailable}
        else
          pattern = Excerpts.pattern(text)

          hits =
            Enum.map(hits, fn hit ->
              {current_text, hit} = Map.pop(hit, :current_text)
              Map.merge(hit, Excerpts.build(pattern, hit.title, current_text))
            end)

          {:ok, hits}
        end
      end
    end
  end

  defp reader(id) when is_integer(id), do: %User{id: id}
  defp reader(nil), do: nil

  defp article_source(thread, refs, filter, matches, actor) do
    visible = Pagination.public_binding_ids(thread, actor)

    base =
      from(a in Article,
        as: :article,
        join: b in ArticleBinding,
        as: :article_binding,
        on: b.article_id == a.id,
        join: c in Community,
        as: :community,
        on: c.id == b.community_id,
        join: p in ArticlePublic,
        as: :head,
        on: p.article_id == a.id,
        join: l in ArticleLifecycle,
        as: :lifecycle,
        on: l.article_id == a.id,
        where: b.id in subquery(visible) and c.ref in ^refs and a.thread == ^thread,
        select: %{
          id: a.id,
          binding_id: b.id,
          thread: a.thread,
          community_ref: c.ref,
          inner_id: b.inner_id,
          title: p.title,
          snapshot_id: p.snapshot_id
        }
      )

    base =
      if matches do
        where(instance_source(base), ^matches)
      else
        base
      end

    fields =
      field_sources(:article, :article_binding, :lifecycle)
      |> Map.put(:title, source_field(:title, {:field, :head, :title}))
      |> Map.put(:tag, source_field(:tag, {:predicate, &tag/2}))

    with {:ok, base, fields} <- stats(base, fields, filter, not is_nil(matches)) do
      {:ok, base,
       Map.merge(@specification, %{schema: Article, binding: :article_binding, fields: fields})}
    end
  end

  defp instance_source(base) do
    from([article_binding: b, article: a, community: c] in base,
      join: i in BindingInstance,
      as: :instance,
      on:
        i.physical_binding_id == b.id and i.article_id == a.id and
          i.community_id == b.community_id and i.community_ref == c.ref and is_nil(i.closed_at),
      left_join: d in assoc(c, :dashboard),
      as: :dashboard
    )
  end

  defp source(:article, thread, refs, filter), do: article_source(thread, refs, filter, nil, nil)

  defp source(:comment, thread, refs, _) do
    query = CMS.Gate.scope(Comment, nil, :list, CommentContext.all_public())

    base =
      from([c, gate_comment_binding: b, gate_community: site, gate_comment_lifecycle: l] in query,
        where: c.thread == ^thread and site.ref in ^refs and l.state == :visible,
        select: %{
          id: c.id,
          binding_id: b.id,
          thread: c.thread,
          article_id: c.article_id,
          community_ref: site.ref,
          inner_id: c.inner_id,
          article_inner_id: b.inner_id
        }
      )

    fields =
      field_sources(:comment, :gate_comment_binding, :gate_comment_lifecycle)
      |> Map.put(:inserted_at, source_field(:inserted_at, {:field, :comment, :inserted_at}))

    {:ok, from(c in base, as: :comment),
     Map.merge(@specification, %{schema: Comment, binding: :gate_comment_binding, fields: fields})}
  end

  defp field_sources(type, binding, lifecycle) do
    %{
      type: source_field(:type, {:predicate, fn op, value -> type_match(type, op, value) end}),
      thread: source_field(:thread, {:field, binding, :thread}),
      state: source_field(:state, {:predicate, &state_match(lifecycle, &1, &2)})
    }
  end

  defp source_field(name, source), do: Map.put(@fields[name], :source, source)

  defp type_match(type, :eq, value), do: {:ok, dynamic(^(type == value))}
  defp type_match(type, :in, values), do: {:ok, dynamic(^(type in values))}

  @doc "按共享检索状态标签比较，不将跨资源标签转成存储枚举。"
  def state_match(lifecycle, :eq, state), do: state_match(lifecycle, :in, [state])

  def state_match(lifecycle, :in, states) do
    labels = Enum.map(states, &Atom.to_string/1)
    {:ok, dynamic([{^lifecycle, row}], type(row.state, :string) in ^labels)}
  end

  defp tag(:eq, value), do: tag(:in, [value])

  defp tag(:in, values) do
    query =
      from(t in ArticleBindingTag,
        join: tag in CommunityTag,
        on: t.tag_id == tag.id,
        where: t.article_binding_id == parent_as(:article_binding).id and tag.slug in ^values,
        select: 1
      )

    {:ok, dynamic(exists(subquery(query)))}
  end

  defp stats(base, fields, filter, display?) do
    if display? or votes?(filter) do
      query =
        from([article: a] in base,
          left_join: s in ArticleStats,
          as: :stats,
          on: s.article_id == a.id and s.thread == a.thread,
          left_join: r in ReactionStats,
          as: :reaction,
          on: r.article_id == a.id and r.type == "upvote" and r.emotion == "fixed",
          left_join: f in StatsPublicationFence,
          as: :fence,
          on:
            f.target_type == "article" and f.target_ref == type(a.id, :string) and
              f.type == "upvote" and f.emotion == "fixed"
        )

      unavailable =
        from([stats: s, reaction: r, fence: f] in query,
          where:
            is_nil(s.id) or f.deleted or f.repair_required or
              (f.latest_revision > 0 and is_nil(r.id))
        )

      if votes?(filter) and Repo.exists?(unavailable) do
        {:error, :source_unavailable}
      else
        query = if display?, do: display_counts(query), else: ready_counts(query)

        count = dynamic([reaction: r], coalesce(r.count, 0))
        {:ok, query, Map.put(fields, :upvotes, source_field(:upvotes, {:value, count, :integer}))}
      end
    else
      {:ok, base, fields}
    end
  end

  defp ready_counts(query) do
    from([stats: s, reaction: r, fence: f] in query,
      where:
        not is_nil(s.id) and
          (is_nil(f.id) or
             (not f.deleted and not f.repair_required and
                (f.latest_revision == 0 or not is_nil(r.id))))
    )
  end

  defp display_counts(query) do
    from([stats: s, reaction: r, fence: f] in query,
      select_merge: %{
        comments_count: s.comments_count,
        upvotes_count:
          fragment(
            "CASE WHEN ? IS NULL OR ? OR ? OR (? > 0 AND ? IS NULL) THEN NULL ELSE COALESCE(?, 0) END",
            s.id,
            f.deleted,
            f.repair_required,
            f.latest_revision,
            r.id,
            r.count
          )
      }
    )
  end

  defp votes?({_, :upvotes, _}), do: true
  defp votes?({:not, child}), do: votes?(child)
  defp votes?({op, children}) when op in [:and, :or], do: Enum.any?(children, &votes?/1)
  defp votes?(_), do: false
end
