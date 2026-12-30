defmodule GroupherServer.CMS.Articles.CoAuthors.Query do
  @moduledoc """
  Actor-scoped Article co-author and request reads.

      canonical Article + viewer -> manager or subject filter -> paged records
  """

  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Pagi, Repo}
  alias Accounts.Model.User
  alias CMS.Articles.CoAuthors.{Effects, Requests}

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticleCoAuthor,
    ArticleCoAuthorRequest,
    Author,
    CommunityLifecycle
  }

  alias Helper.ORM
  alias Helper.ORM.Pagi.Order

  @doc "Lists the actor's own Article co-author memberships."
  def own_memberships(%User{id: user_id}) when is_integer(user_id) do
    {:ok,
     Repo.all(
       from(member in ArticleCoAuthor,
         join: author in Author,
         on: author.id == member.author_id,
         where: author.user_id == ^user_id,
         select: %{member_id: member.id, article_id: member.article_id, revision: member.revision}
       )
     )}
  end

  def own_memberships(_), do: {:error, :permission_denied}

  @doc "Lists pending co-author requests the actor initiated or received."
  def own_pending_requests(%User{id: user_id}) when is_integer(user_id) do
    {:ok,
     Repo.all(
       from(r in ArticleCoAuthorRequest,
         where:
           r.status == :pending and (r.subject_user_id == ^user_id or r.created_by_id == ^user_id),
         select: %{
           id: r.id,
           revision: r.revision,
           subject_user_id: r.subject_user_id,
           created_by_id: r.created_by_id
         }
       )
     )}
  end

  def own_pending_requests(_), do: {:error, :permission_denied}

  @doc "Pages Article members; only an Article manager sees the full roster and permissions."
  def members(%Article{} = article, %User{} = actor, pagi_input) do
    with {:ok, :pass} <- manager(article, actor),
         {:ok, pagi} <- Pagi.from_input(pagi_input) do
      query =
        from(member in ArticleCoAuthor,
          where: member.article_id == ^article.id,
          join: author in Author,
          on: author.id == member.author_id,
          join: user in User,
          on: user.id == author.user_id,
          select: {member, user}
        )

      with {:ok, page} <-
             ORM.pagi(query, pagi,
               for: ArticleCoAuthor,
               order: %Order{
                 fields: [:inserted_at, :id],
                 directions: [:desc, :desc],
                 cursor_fields: [:inserted_at, :id]
               },
               surface: "articles.coauthors.members",
               query_fingerprint: fingerprint({article.id, actor.id})
             ) do
        entries =
          Enum.map(page.entries, fn {member, user} ->
            %{
              member_id: member.id,
              article_id: member.article_id,
              author_id: member.author_id,
              revision: member.revision,
              permissions: permission_keys(member.permissions),
              joined_at: member.joined_at,
              user: user
            }
          end)

        {:ok, %{page | entries: entries}}
      end
    end
  end

  @doc "Searches bounded invite candidates for an Article manager, excluding its owner, members, and pending subjects."
  def candidates(%Article{} = article, %User{} = actor, name) when is_binary(name) do
    with {:ok, :pass} <- manager(article, actor),
         name <- String.trim(name),
         true <- name != "",
         {:ok, users} <- Accounts.search_users(name) do
      member_user_ids =
        from(member in ArticleCoAuthor,
          join: author in Author,
          on: author.id == member.author_id,
          where: member.article_id == ^article.id,
          select: author.user_id
        )
        |> Repo.all()
        |> MapSet.new()

      pending_user_ids =
        from(request in ArticleCoAuthorRequest,
          where: request.article_id == ^article.id and request.status == :pending,
          select: request.subject_user_id
        )
        |> Repo.all()
        |> MapSet.new()

      owner_user_id =
        case Repo.get(Author, article.author_id) do
          %Author{user_id: user_id} -> user_id
          _ -> nil
        end

      excluded = member_user_ids |> MapSet.union(pending_user_ids) |> MapSet.put(owner_user_id)

      {:ok,
       users
       |> Enum.reject(&MapSet.member?(excluded, &1.id))}
    else
      false -> {:ok, []}
      {:error, _reason} = error -> error
    end
  end

  def candidates(_, _, _), do: {:error, :invalid_article_co_author_candidate_search}

  @doc "Pages requests visible to the manager or current request subject."
  def requests(%Article{} = article, %User{} = actor, pagi_input) do
    manager? = manager?(article, actor)

    with {:ok, pagi} <- Pagi.from_input(pagi_input) do
      query =
        from(request in ArticleCoAuthorRequest,
          where: request.article_id == ^article.id,
          where: ^manager? or request.subject_user_id == ^actor.id
        )

      with {:ok, page} <-
             ORM.pagi(query, pagi,
               for: ArticleCoAuthorRequest,
               order: %Order{
                 fields: [:inserted_at, :id],
                 directions: [:desc, :desc],
                 cursor_fields: [:inserted_at, :id]
               },
               surface: "articles.coauthors.requests",
               query_fingerprint: fingerprint({article.id, actor.id, manager?})
             ) do
        entries = Enum.map(page.entries, &present_request/1)
        {:ok, %{page | entries: entries}}
      end
    end
  end

  @doc "Returns only the viewer's effective Article permissions after visibility checks."
  def permissions(%Article{} = article, %User{} = actor) do
    with {:ok, scope} <- CMS.Gate.PassportAccess.article_scope(actor, article),
         {:ok, manager?} <-
           GroupherServer.Passport.allowed?(actor, scope, "article.author.manage") do
      public? = public_article?(article, actor)

      member? = not is_nil(scope.membership)

      if public? or manager? or member? do
        {:ok,
         %{
           article_id: article.id,
           is_owner: scope.owner_user_id == actor.id,
           permissions: effective_permissions(scope, actor)
         }}
      else
        {:error, :article_not_found}
      end
    end
  end

  defp public_article?(%Article{thread: :doc} = article, actor) do
    article
    |> public_scope(actor, CMS.Gate.Context.Scope.Doc.public())
  end

  defp public_article?(%Article{} = article, actor) do
    article
    |> public_scope(actor, CMS.Gate.Context.Scope.Article.public(article.thread))
  end

  defp public_scope(article, actor, context) do
    query = CMS.Gate.scope(Article, actor, :list, context)

    case query do
      %Ecto.Query{} = query ->
        Repo.exists?(from(candidate in query, where: candidate.id == ^article.id))

      _ ->
        false
    end
  end

  @doc "Loads one Article by ID for the GraphQL request boundary."
  def load_article(article_id) when is_binary(article_id) do
    case Repo.get(Article, article_id) |> maybe_preload_author() do
      %Article{} = article -> {:ok, article}
      nil -> {:error, :article_not_found}
    end
  end

  def load_article(_), do: {:error, :article_not_found}

  @doc "Loads one co-author request by ID for the command facade."
  def load_request(request_id) when is_binary(request_id) do
    case Repo.get(ArticleCoAuthorRequest, request_id) do
      %ArticleCoAuthorRequest{} = request -> {:ok, request}
      nil -> {:error, :request_not_found}
    end
  end

  @doc """
  核对 `{请求 UUID, 文章 UUID, 请求修订, 事件}` 并返回当前可见的原发生集合。

  复用详情的文章权限与管理 Gate；同一篇文章只复核一次。本查询不提供收件箱扫描的授权修订。
  """
  def visible_request_occurrences(%User{} = actor, candidates)
      when is_list(candidates) and length(candidates) <= 500 do
    ids =
      for {id, _, _, _} <- candidates, Ecto.UUID.cast(id) == {:ok, id}, do: id

    if length(ids) == length(candidates) do
      {:ok, visible_occurrences(request_rows(ids), MapSet.new(candidates), actor)}
    else
      {:error, :permission_denied}
    end
  end

  def visible_request_occurrences(_, _), do: {:error, :permission_denied}

  @doc "在同一事务核验请求 UUID、原发生和其文章的全部社区依赖。"
  def inbox_request_proofs(%User{} = actor, candidates) when length(candidates) <= 500 do
    ids = for {id, _, _} <- candidates, Ecto.UUID.cast(id) == {:ok, id}, do: id

    with true <- Repo.in_transaction?() and length(ids) == length(candidates),
         rows <- request_rows(ids),
         true <-
           Enum.all?(rows, fn {_, article, _} ->
             article.thread in [:post, :blog, :changelog, :doc]
           end),
         articles = Map.new(rows, fn {request, article, _} -> {request.id, article.id} end),
         {:ok, dependencies} <- request_community_versions(Enum.uniq(Map.values(articles))),
         versions = Map.new(dependencies, fn {_, community, version} -> {community, version} end),
         {:ok, :current} <- verify_community_versions(versions) do
      per_article =
        Enum.group_by(dependencies, &elem(&1, 0), fn {_, community, version} ->
          {Integer.to_string(community), version}
        end)

      expected =
        MapSet.new(candidates, fn {id, revision, event} -> {id, articles[id], revision, event} end)

      trashed = trashed_docs(rows)

      active_rows =
        Enum.reject(rows, fn {_, article, _} ->
          not Map.has_key?(per_article, article.id) or MapSet.member?(trashed, article.id)
        end)

      visible = visible_occurrences(active_rows, expected, actor)

      originals =
        Map.new(rows, fn {request, _, author} ->
          {request.id, Effects.original_recipient(request, %User{id: author.user_id})}
        end)

      deadlines =
        Map.new(rows, fn {request, _, _} ->
          {request.id, if(request.status == :pending, do: request.expires_at)}
        end)

      {:ok,
       Map.new(expected, fn {id, article, revision, event} = occurrence ->
         {{id, revision, event},
          {MapSet.member?(visible, occurrence) and
             (event != :created or originals[id] == actor.id),
           Map.new(Map.get(per_article, article, [])), deadlines[id]}}
       end)}
    else
      _ -> {:error, :unavailable}
    end
  end

  @doc "区分有效请求身份和已永久清除绑定的 Doc。"
  def request_source?(request_id, article_id) do
    Repo.exists?(
      from(request in ArticleCoAuthorRequest,
        join: article in Article,
        on: article.id == request.article_id,
        join: binding in ArticleBinding,
        on: binding.article_id == article.id,
        where:
          request.id == ^request_id and article.id == ^article_id and
            article.thread in [:post, :blog, :changelog, :doc]
      )
    )
  end

  defp trashed_docs(rows) do
    case for({_, %{thread: :doc, id: id}, _} <- rows, do: id) |> Enum.uniq() do
      [] ->
        MapSet.new()

      ids ->
        from(doc in GroupherServer.CMS.Docs.Trash.unplaced(),
          where: doc.article_id in ^ids,
          select: doc.article_id
        )
        |> Repo.all()
        |> MapSet.new()
    end
  end

  @doc "锁定现行社区版本；遇到并发写入不等待，避免反向等待已持账号锁的事务。"
  def verify_community_versions(versions) when map_size(versions) == 0, do: {:ok, :current}

  def verify_community_versions(versions) when is_map(versions) and map_size(versions) <= 128 do
    if Repo.in_transaction?() do
      ids = Map.keys(versions)

      current =
        Repo.all(
          from(lifecycle in CommunityLifecycle,
            where: lifecycle.community_id in ^ids,
            order_by: lifecycle.community_id,
            lock: "FOR SHARE SKIP LOCKED",
            select: {lifecycle.community_id, lifecycle.version}
          )
        )
        |> Map.new()

      cond do
        current == versions -> {:ok, :current}
        map_size(current) != map_size(versions) -> {:error, :unavailable}
        true -> {:error, :stale_scan}
      end
    else
      {:error, :unavailable}
    end
  end

  def verify_community_versions(_), do: {:error, :unavailable}

  @doc "隔离采集候选文章的社区可见性依赖。版本快照用于比较连续性，不能代替 Gate。"
  def request_community_versions(article_ids)
      when is_list(article_ids) and length(article_ids) <= 500 do
    versions =
      Repo.all(
        from(binding in ArticleBinding,
          left_join: lifecycle in CommunityLifecycle,
          on: lifecycle.community_id == binding.community_id,
          where: binding.article_id in ^article_ids,
          limit: 4097,
          select: {binding.article_id, binding.community_id, lifecycle.version}
        )
      )

    if length(versions) <= 4096 and
         Enum.all?(versions, fn {_, _, version} -> is_integer(version) end) do
      {:ok, MapSet.new(versions)}
    else
      {:error, :unavailable}
    end
  end

  defp request_rows(ids) do
    Repo.all(
      from(request in ArticleCoAuthorRequest,
        join: article in Article,
        on: article.id == request.article_id,
        join: author in assoc(article, :author),
        where: request.id in ^ids,
        select: {request, article, author}
      )
    )
  end

  defp visible_occurrences(requests, expected, actor) do
    now = DateTime.utc_now()

    requests
    |> Enum.filter(fn {request, _, _} ->
      current_request?(request, now) and MapSet.member?(expected, request_occurrence(request))
    end)
    |> Enum.group_by(
      fn {_, article, author} -> %{article | author: author} end,
      fn {request, _, _} -> request end
    )
    |> Enum.flat_map(fn {article, requests} ->
      if match?({:ok, _}, permissions(article, actor)) do
        manager? =
          Enum.any?(requests, &(&1.subject_user_id != actor.id)) and manager?(article, actor)

        for request <- requests, request.subject_user_id == actor.id or manager? do
          request_occurrence(request)
        end
      else
        []
      end
    end)
    |> MapSet.new()
  end

  defp request_occurrence(request) do
    event = if request.status == :pending, do: :created, else: request.status
    {request.id, request.article_id, request.revision, event}
  end

  defp current_request?(%{status: :pending, revision: revision} = request, now) do
    match?({:ok, :pass}, Requests.pending(request, revision, now))
  end

  defp current_request?(_, _), do: true

  @doc "Loads the current member row for one Article User, if a membership exists."
  def member_for_user(%Article{} = article, user_id) when is_integer(user_id) do
    with %Author{} = author <- Repo.get_by(Author, user_id: user_id) do
      Repo.get_by(ArticleCoAuthor, article_id: article.id, author_id: author.id)
    else
      nil -> nil
    end
  end

  def member_for_user(_, _), do: nil

  @doc "Rejects legacy default-copy paths for an active co-author of this Article."
  def reject_member_working_copy_access(%Article{thread: :doc} = article, %User{} = actor) do
    case member_for_user(article, actor.id) do
      %ArticleCoAuthor{} -> {:error, CMS.Gate.ErrorCat.permission_denied()}
      nil -> {:ok, :pass}
    end
  end

  def reject_member_working_copy_access(_, _), do: {:ok, :pass}

  @doc "Returns the current manager check using the Article scoped Gate action."
  def manager?(%Article{} = article, %User{} = actor) do
    case CMS.Gate.access_check(actor, :manage_coauthors, article) do
      {:ok, _} -> true
      _ -> false
    end
  end

  defp manager(article, actor) do
    if manager?(article, actor), do: {:ok, :pass}, else: {:error, :permission_denied}
  end

  defp maybe_preload_author(%Article{author: %Ecto.Association.NotLoaded{}} = article) do
    Repo.preload(article, author: :user)
  end

  defp maybe_preload_author(%Article{} = article), do: article

  defp effective_permissions(scope, actor) do
    {:ok, entries} = GroupherServer.Passport.catalog(:article)

    Enum.flat_map(entries, fn entry ->
      case GroupherServer.Passport.allowed?(actor, scope, entry.action) do
        {:ok, true} -> [entry.action]
        _ -> []
      end
    end)
  end

  @doc "Projects a co-author request into the actor-facing request result shape."
  def present_request(%ArticleCoAuthorRequest{} = request) do
    %{
      id: request.id,
      article_id: request.article_id,
      subject_user_id: request.subject_user_id,
      created_by_id: request.created_by_id,
      type: request.type,
      status: request.status,
      decision: request.decision,
      revision: request.revision,
      proposed_permissions: request.proposed_permissions,
      approved_permissions: request.approved_permissions,
      expires_at: request.expires_at,
      decided_at: request.decided_at,
      cancelled_at: request.cancelled_at,
      subject_user: Repo.get(User, request.subject_user_id),
      created_by: Repo.get(User, request.created_by_id)
    }
  end

  @doc "Presents a member mutation result with the required stable User identity."
  def present_member(%ArticleCoAuthor{} = member) do
    with %Author{user_id: user_id} <- Repo.get(Author, member.author_id),
         %User{} = user <- Repo.get(User, user_id) do
      {:ok,
       %{
         member_id: member.id,
         article_id: member.article_id,
         author_id: member.author_id,
         revision: member.revision,
         permissions: permission_keys(member.permissions),
         joined_at: member.joined_at,
         user: user
       }}
    else
      _ -> {:error, :article_co_author_not_found}
    end
  end

  defp permission_keys(permissions) do
    permissions
    |> Enum.filter(fn {_key, value} -> value == true end)
    |> Enum.map(&elem(&1, 0))
    |> Enum.sort()
  end

  defp fingerprint(value), do: :erlang.term_to_binary(value) |> Base.encode64()
end
