defmodule GroupherServer.CMS.SearchArtiments.Structured do
  @moduledoc """
  只执行单类型、单线程的结构条件。绑定和权限先于字段、排序和限量。

      Gate -> 当前绑定 -> 统计就绪 -> QueryBuilder -> Pagi 或建议
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo, Search}
  alias CMS.Articles.Pagination
  alias CMS.Communities.Enable
  alias CMS.Gate.Context.Scope.Comment, as: CommentContext
  alias CMS.Interactions.Model.{ReactionStats, StatsPublicationFence}

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticleLifecycle,
    ArticlePublic,
    ArticleStats,
    ArticleBindingTag,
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

  defp source(:article, thread, refs, filter) do
    visible = Pagination.public_binding_ids(thread)

    base =
      from(a in Article,
        as: :article,
        join: b in ArticleBinding,
        as: :article_binding,
        on: b.article_id == a.id,
        join: c in Community,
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

    fields =
      field_sources(:article, :article_binding, :lifecycle)
      |> Map.put(:title, source_field(:title, {:field, :head, :title}))
      |> Map.put(:tag, source_field(:tag, {:predicate, &tag/2}))

    with {:ok, base, fields} <- stats(base, fields, filter) do
      {:ok, base,
       Map.merge(@specification, %{schema: Article, binding: :article_binding, fields: fields})}
    end
  end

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

  defp state_match(lifecycle, :eq, state), do: state_match(lifecycle, :in, [state])

  defp state_match(lifecycle, :in, states) do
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

  defp stats(base, fields, filter) do
    if votes?(filter) do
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

      if Repo.exists?(unavailable) do
        {:error, :source_unavailable}
      else
        query =
          from([stats: s, reaction: r, fence: f] in query,
            where:
              not is_nil(s.id) and
                (is_nil(f.id) or
                   (not f.deleted and not f.repair_required and
                      (f.latest_revision == 0 or not is_nil(r.id))))
          )

        count = dynamic([reaction: r], coalesce(r.count, 0))
        {:ok, query, Map.put(fields, :upvotes, source_field(:upvotes, {:value, count, :integer}))}
      end
    else
      {:ok, base, fields}
    end
  end

  defp votes?({_, :upvotes, _}), do: true
  defp votes?({:not, child}), do: votes?(child)
  defp votes?({op, children}) when op in [:and, :or], do: Enum.any?(children, &votes?/1)
  defp votes?(_), do: false
end
