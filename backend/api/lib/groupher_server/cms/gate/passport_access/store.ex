defmodule GroupherServer.CMS.Gate.PassportAccess.Store do
  @moduledoc """
  Persists Passport facts inside the transaction owned by a domain command.

      command lock and actor admission -> Store -> versioned authorization row

  The caller must lock the target User and load the current row in that same
  transaction before calling these functions. This module does not authorize
  the acting user or change root status.
  """

  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Repo}
  alias CMS.Model.{Article, ArticleCoAuthor, Author, Community, CommunityAdmin}
  alias GroupherServer.Passport
  alias Passport.Model.GlobalPassport
  alias Passport.Scope.Global, as: GlobalScope
  alias Passport.Scope.Community, as: CommunityScope
  alias Accounts.Model.User

  @doc "Loads actor and owner facts from an already located Article with its Author preloaded."
  def article_scope(%User{id: user_id}, %CMS.Model.Article{
        id: id,
        author: %CMS.Model.Author{user_id: owner_id}
      })
      when is_integer(user_id) and is_binary(id) and is_integer(owner_id) do
    with {:ok, global} <- Passport.global_facts(user_id),
         {:ok, membership} <- article_facts(user_id, id) do
      {:ok, Passport.article_scope(user_id, id, owner_id, global, membership)}
    end
  end

  def article_scope(_, _), do: {:error, :invalid_scope}

  @doc "一次读取当前账号的全局权限、指定社区管理身份与单篇共同编辑身份。"
  def access_scopes(
        %User{id: user_id},
        %Community{id: community_id},
        %Article{id: article_id, author: %Author{user_id: owner_id}}
      )
      when is_integer(user_id) and is_integer(community_id) and is_binary(article_id) and
             is_integer(owner_id) do
    query =
      from(u in User,
        where: u.id == ^user_id,
        left_join: g in GlobalPassport,
        on: g.user_id == u.id,
        left_join: c in CommunityAdmin,
        on: c.user_id == u.id and c.community_id == ^community_id,
        left_join: a in Author,
        on: a.user_id == u.id,
        left_join: m in ArticleCoAuthor,
        on: m.author_id == a.id and m.article_id == ^article_id,
        select: {g, c, m}
      )

    # 外键确保无账号就没有授权行，沿用三个独立查询对缺失身份的结果。
    {global_row, community_row, article_row} = Repo.one(query) || {nil, nil, nil}

    with {:global, {:ok, global}} <- {:global, Passport.global_row_facts(global_row)},
         {:community, {:ok, community}} <- {:community, normalize_community(community_row)},
         {:article, {:ok, membership}} <- {:article, normalize_membership(article_row)} do
      {:ok,
       %{
         global: %GlobalScope{actor_id: user_id, global: global},
         community: Passport.community_scope(user_id, community_id, global, community),
         article: Passport.article_scope(user_id, article_id, owner_id, global, membership)
       }}
    else
      {scope, {:error, reason}} -> {:error, {scope, reason}}
    end
  end

  def access_scopes(_, _, _), do: {:error, :invalid_scope}

  @doc "在同一请求中按文章批量读取共同作者事实，逐项构造原有权限范围。"
  def article_scopes(%User{id: user_id}, articles, global) when is_list(articles) do
    ids = Enum.map(articles, & &1.id)

    members =
      Repo.all(
        from(m in ArticleCoAuthor,
          join: a in Author,
          on: a.id == m.author_id,
          where: a.user_id == ^user_id and m.article_id in ^ids
        )
      )
      |> Map.new(&{&1.article_id, &1})

    Enum.reduce_while(articles, {:ok, %{}}, fn article, {:ok, scopes} ->
      with %Author{user_id: owner} when is_integer(owner) <- article.author,
           {:ok, membership} <- normalize_membership(members[article.id]) do
        scope = Passport.article_scope(user_id, article.id, owner, global, membership)
        {:cont, {:ok, Map.put(scopes, article.id, scope)}}
      else
        _ -> {:halt, {:error, :invalid_scope}}
      end
    end)
  end

  @doc "Reads only the current user's membership for one canonical Article."
  def article_facts(user_id, article_id) when is_integer(user_id) and is_binary(article_id) do
    from(member in ArticleCoAuthor,
      join: author in Author,
      on: author.id == member.author_id,
      where: member.article_id == ^article_id and author.user_id == ^user_id
    )
    |> Repo.one()
    |> normalize_membership()
  end

  def article_facts(_, _), do: {:error, :invalid_scope}

  defp normalize_membership(nil), do: {:ok, nil}

  defp normalize_membership(%ArticleCoAuthor{} = member) do
    with {:ok, permissions} <- Passport.validate_permissions(:article, member.permissions) do
      {:ok, %{member_id: member.id, revision: member.revision, permissions: permissions}}
    end
  end

  @doc "Reads Community Passport facts scoped to one user and one Community."
  def community_facts(user_id, community_id)
      when is_integer(user_id) and is_integer(community_id) do
    CommunityAdmin
    |> Repo.get_by(user_id: user_id, community_id: community_id)
    |> normalize_community()
  end

  def community_facts(_, _), do: {:error, :invalid_scope}

  defp normalize_community(nil) do
    {:ok, %{member_id: nil, revision: nil, is_lord: false, permissions: %{}}}
  end

  defp normalize_community(%CommunityAdmin{} = member) do
    with {:ok, permissions} <- Passport.validate_permissions(:community, member.permissions) do
      {:ok,
       %{
         member_id: member.id,
         revision: member.revision,
         is_lord: member.is_lord,
         permissions: permissions
       }}
    end
  end

  @doc "Loads Passport facts for the already located Community and current actor."
  def community_scope(%User{id: user_id}, %Community{id: community_id})
      when is_integer(user_id) and is_integer(community_id) do
    with {:ok, global} <- Passport.global_facts(user_id),
         {:ok, community} <- community_facts(user_id, community_id) do
      {:ok, Passport.community_scope(user_id, community_id, global, community)}
    end
  end

  def community_scope(_, _), do: {:error, :invalid_scope}

  @doc "批量读取当前用户在已定位社区上的 Passport scope。"
  def community_scopes(%User{id: user_id}, community_ids) when is_list(community_ids) do
    with {:ok, global} <- Passport.global_facts(user_id) do
      rows =
        from(member in CommunityAdmin,
          where: member.user_id == ^user_id and member.community_id in ^community_ids
        )
        |> Repo.all()
        |> Map.new(&{&1.community_id, &1})

      scopes =
        Enum.reduce(community_ids, %{}, fn community_id, acc ->
          case normalize_community(Map.get(rows, community_id)) do
            {:ok, facts} ->
              scope = Passport.community_scope(user_id, community_id, global, facts)
              Map.put(acc, community_id, scope)

            {:error, _} ->
              acc
          end
        end)

      {:ok, scopes}
    end
  end

  @doc "Returns current review-read grants from canonical Global and Community Passport rows."
  def review_scope_grants(%User{id: user_id} = actor) when is_integer(user_id) do
    with {:ok, %GlobalScope{global: global} = global_scope} <- Passport.global_scope(actor),
         {:ok, platform?} <-
           Passport.allowed?(
             actor,
             global_scope,
             GroupherServer.Passport.GateAction.review_platform_read()
           ) do
      community_ids =
        if global.is_root do
          []
        else
          Repo.all(
            from(member in CommunityAdmin,
              where: member.user_id == ^user_id,
              select: %{
                community_id: member.community_id,
                is_lord: member.is_lord,
                permissions: member.permissions
              }
            )
          )
          |> Enum.reduce([], fn member, ids ->
            with {:ok, permissions} <-
                   Passport.validate_permissions(:community, member.permissions),
                 scope <- %CommunityScope{
                   actor_id: user_id,
                   community_id: member.community_id,
                   global: global,
                   community: %{is_lord: member.is_lord, permissions: permissions}
                 },
                 {:ok, true} <-
                   Passport.allowed?(
                     actor,
                     scope,
                     GroupherServer.Passport.GateAction.review_read()
                   ) do
              [member.community_id | ids]
            else
              _ -> ids
            end
          end)
        end

      {:ok,
       %{
         platform?: platform?,
         community_all?: global.is_root,
         community_ids: Enum.uniq(community_ids)
       }}
    end
  end

  def review_scope_grants(_), do: {:error, :invalid_scope}

  @doc """
  Builds a query predicate for the current Passport facts required by an action.

  Community predicates may target a fixed Community id or correlate against a
  named Community binding already present in the caller's query.
  """
  def action_predicate(user_id, scope, action, thread \\ nil)

  def action_predicate(user_id, :global, action, thread) when is_integer(user_id) do
    with {:ok, %{scope: :global, grantable: grantable}} <- Passport.action(action),
         {:ok, :pass} <- require_action_thread_for_predicate(action, thread),
         {:ok, requirements} <- Passport.requirements(action, thread),
         {:ok, root_query} <- valid_permissions_query(GlobalPassport, user_id, :global),
         root_query <-
           where(root_query, [passport_member: passport], passport.is_root),
         {:ok, root_query} <- select_one(root_query) do
      if grantable do
        with {:ok, grant_query} <- valid_permissions_query(GlobalPassport, user_id, :global),
             grant_query <- where_action_permissions(grant_query, [action | requirements]),
             {:ok, grant_query} <- select_one(grant_query) do
          {:ok, union_permission_queries([root_query, grant_query])}
        end
      else
        {:ok, root_query}
      end
    else
      {:ok, _metadata} -> {:error, :permission_scope_mismatch}
      {:error, _reason} = error -> error
    end
  end

  def action_predicate(user_id, {:community, community_id}, action, thread)
      when is_integer(user_id) and is_integer(community_id) do
    with {:ok, %{scope: :community, grantable: grantable}} <- Passport.action(action),
         {:ok, :pass} <- require_action_thread_for_predicate(action, thread),
         {:ok, requirements} <- Passport.requirements(action, thread),
         {:ok, global_root_query} <- valid_permissions_query(GlobalPassport, user_id, :global),
         global_root_query <-
           where(global_root_query, [passport_member: passport], passport.is_root),
         {:ok, global_root_query} <- select_one(global_root_query),
         {:ok, community_lord_query} <-
           valid_permissions_query(CommunityAdmin, user_id, :community),
         community_lord_query <-
           where(
             community_lord_query,
             [passport_member: member],
             member.community_id == ^community_id and member.is_lord
           ),
         {:ok, community_lord_query} <- select_one(community_lord_query) do
      if grantable do
        with {:ok, community_grant_query} <-
               valid_permissions_query(CommunityAdmin, user_id, :community),
             community_grant_query <-
               where(
                 community_grant_query,
                 [passport_member: member],
                 member.community_id == ^community_id
               ),
             community_grant_query <-
               where_action_permissions(community_grant_query, [action | requirements]),
             {:ok, community_grant_query} <- select_one(community_grant_query) do
          {:ok,
           union_permission_queries([
             global_root_query,
             community_lord_query,
             community_grant_query
           ])}
        end
      else
        {:ok, union_permission_queries([global_root_query, community_lord_query])}
      end
    else
      {:ok, _metadata} -> {:error, :permission_scope_mismatch}
      {:error, _reason} = error -> error
    end
  end

  def action_predicate(user_id, {:community_binding, binding_name}, action, thread)
      when is_integer(user_id) and is_atom(binding_name) do
    with {:ok, %{scope: :community, grantable: grantable}} <- Passport.action(action),
         {:ok, :pass} <- require_action_thread_for_predicate(action, thread),
         {:ok, requirements} <- Passport.requirements(action, thread),
         {:ok, global_root_query} <- valid_permissions_query(GlobalPassport, user_id, :global),
         global_root_query <-
           where(global_root_query, [passport_member: passport], passport.is_root),
         {:ok, global_root_query} <- select_one(global_root_query),
         {:ok, community_lord_query} <-
           valid_permissions_query(CommunityAdmin, user_id, :community),
         community_lord_query <-
           where(
             community_lord_query,
             [passport_member: member],
             member.community_id == field(parent_as(^binding_name), :id) and member.is_lord
           ),
         {:ok, community_lord_query} <- select_one(community_lord_query) do
      if grantable do
        with {:ok, community_grant_query} <-
               valid_permissions_query(CommunityAdmin, user_id, :community),
             community_grant_query <-
               where(
                 community_grant_query,
                 [passport_member: member],
                 member.community_id == field(parent_as(^binding_name), :id)
               ),
             community_grant_query <-
               where_action_permissions(community_grant_query, [action | requirements]),
             {:ok, community_grant_query} <- select_one(community_grant_query) do
          {:ok,
           union_permission_queries([
             global_root_query,
             community_lord_query,
             community_grant_query
           ])}
        end
      else
        {:ok, union_permission_queries([global_root_query, community_lord_query])}
      end
    else
      {:ok, _metadata} -> {:error, :permission_scope_mismatch}
      {:error, _reason} = error -> error
    end
  end

  def action_predicate(_, _, _, _), do: {:error, :invalid_scope}

  defp valid_permissions_query(schema, user_id, scope) do
    query =
      from(passport in schema,
        as: :passport_member,
        where: passport.user_id == ^user_id
      )

    case permissions_valid_predicates(scope) do
      {:ok, predicates} ->
        {:ok, Enum.reduce(predicates, query, fn predicate, acc -> where(acc, ^predicate) end)}

      {:error, _reason} = error ->
        error
    end
  end

  defp select_one(query), do: {:ok, select(query, 1)}

  defp union_permission_queries([query]), do: query

  defp union_permission_queries([query | rest]) do
    Enum.reduce(rest, query, fn next_query, combined ->
      union_all(combined, ^next_query)
    end)
  end

  defp where_action_permissions(query, actions) do
    Enum.reduce(actions, query, fn action, acc ->
      where(acc, ^permission_predicate(action))
    end)
  end

  defp permission_predicate(action) do
    dynamic(
      [],
      fragment(
        "? -> ? = 'true'::jsonb",
        field(as(:passport_member), :permissions),
        ^action
      )
    )
  end

  defp permissions_valid_predicates(scope) do
    case Passport.catalog(scope) do
      {:ok, entries} ->
        grantable_actions =
          entries
          |> Enum.filter(& &1.metadata.grantable)
          |> Enum.map(& &1.action)

        allowed_keys_path =
          case grantable_actions do
            [] ->
              "$.keyvalue()"

            actions ->
              allowed = Enum.map_join(actions, " || ", &"@.key == #{Jason.encode!(&1)}")
              "$.keyvalue() ? (!(#{allowed}))"
          end

        invalid_type_path = "$.* ? (@.type() != \"boolean\")"

        invalid_dependencies_path =
          entries
          |> Enum.filter(&(&1.metadata.grantable and &1.metadata.requires != []))
          |> Enum.map_join(" || ", fn %{action: action, metadata: metadata} ->
            action_ref = json_path_key(action)

            requirements =
              Enum.map_join(metadata.requires, " && ", fn required_action ->
                "exists(#{json_path_key(required_action)} ? (@ == true))"
              end)

            "(#{action_ref} == true && !(#{requirements}))"
          end)
          |> case do
            "" -> "$ ? (1 == 0)"
            conditions -> "$ ? (#{conditions})"
          end

        permissions_valid =
          dynamic(
            [],
            fragment(
              "jsonb_typeof(?) = 'object' AND NOT jsonb_path_exists(?, (?::text)::jsonpath) AND NOT jsonb_path_exists(?, (?::text)::jsonpath) AND NOT jsonb_path_exists(?, (?::text)::jsonpath)",
              field(as(:passport_member), :permissions),
              field(as(:passport_member), :permissions),
              ^invalid_type_path,
              field(as(:passport_member), :permissions),
              ^allowed_keys_path,
              field(as(:passport_member), :permissions),
              ^invalid_dependencies_path
            )
          )

        {:ok, [permissions_valid]}

      {:error, _reason} = error ->
        error
    end
  end

  defp json_path_key(action), do: "@." <> Jason.encode!(action)

  defp require_action_thread_for_predicate(action, nil) do
    with {:ok, metadata} <- Passport.action(action) do
      if map_size(metadata.requires_thread) > 0 do
        {:error, :thread_required}
      else
        {:ok, :pass}
      end
    end
  end

  defp require_action_thread_for_predicate(_action, _thread), do: {:ok, :pass}

  @doc "Grants Community permissions to an existing member under the caller's transaction."
  def grant_community_in_transaction(user_id, community_id, %CommunityAdmin{} = member, additions)
      when is_integer(user_id) and is_integer(community_id) and is_map(additions) do
    with {:ok, :pass} <- require_transaction(),
         {:ok, existing} <- community_existing(user_id, community_id, member),
         combined <-
           Map.merge(existing, additions, fn _key, old, value ->
             if value == false, do: old, else: value
           end),
         {:ok, normalized} <- Passport.validate_permissions(:community, combined) do
      CMS.Articles.CoAuthors.ReviewAccess.change_permission(
        user_id,
        community_id,
        existing,
        normalized,
        fn ->
          persist_community(user_id, community_id, member, normalized)
        end
      )
    end
  end

  @doc "Revokes Community permissions and their static dependents."
  def revoke_community_in_transaction(user_id, community_id, %CommunityAdmin{} = member, removals)
      when is_integer(user_id) and is_integer(community_id) and is_list(removals) do
    with {:ok, :pass} <- require_transaction(),
         {:ok, existing} <- community_existing(user_id, community_id, member),
         {:ok, :pass} <- validate_removals(removals, :community),
         remaining <- cascade_removals(existing, removals),
         {:ok, normalized} <- Passport.validate_permissions(:community, remaining) do
      CMS.Articles.CoAuthors.ReviewAccess.change_permission(
        user_id,
        community_id,
        existing,
        normalized,
        fn ->
          persist_community(user_id, community_id, member, normalized)
        end
      )
    end
  end

  defp community_existing(user_id, community_id, %CommunityAdmin{
         user_id: user_id,
         community_id: community_id,
         permissions: permissions
       }) do
    Passport.validate_permissions(:community, permissions)
  end

  defp community_existing(_, _, _), do: {:error, :permission_scope_mismatch}

  defp persist_community(
         user_id,
         community_id,
         %CommunityAdmin{id: id, revision: revision},
         permissions
       ) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    {count, _} =
      CommunityAdmin
      |> where(
        [m],
        m.id == ^id and m.user_id == ^user_id and m.community_id == ^community_id and
          m.revision == ^revision
      )
      |> Repo.update_all(set: [permissions: permissions, updated_at: now], inc: [revision: 1])

    case count do
      1 -> {:ok, Repo.get!(CommunityAdmin, id)}
      0 -> {:error, :permission_revision_conflict}
    end
  end

  @doc "Grants permissions to an existing Article member in the caller transaction."
  def grant_article_in_transaction(
        user_id,
        article_id,
        %CMS.Model.ArticleCoAuthor{} = member,
        additions
      )
      when is_integer(user_id) and is_binary(article_id) and is_map(additions) do
    with {:ok, :pass} <- require_transaction(),
         {:ok, existing} <- article_existing(user_id, article_id, member),
         combined <-
           Map.merge(existing, additions, fn _key, old, value ->
             if value == false, do: old, else: value
           end),
         {:ok, normalized} <- Passport.validate_permissions(:article, combined) do
      persist_article(article_id, member, normalized)
    end
  end

  @doc "Revokes Article permissions and their static dependents in the caller transaction."
  def revoke_article_in_transaction(
        user_id,
        article_id,
        %CMS.Model.ArticleCoAuthor{} = member,
        removals
      )
      when is_integer(user_id) and is_binary(article_id) and is_list(removals) do
    with {:ok, :pass} <- require_transaction(),
         {:ok, existing} <- article_existing(user_id, article_id, member),
         {:ok, :pass} <- validate_removals(removals, :article),
         remaining <- cascade_removals(existing, removals),
         {:ok, normalized} <- Passport.validate_permissions(:article, remaining) do
      persist_article(article_id, member, normalized)
    end
  end

  defp article_existing(user_id, article_id, %CMS.Model.ArticleCoAuthor{
         article_id: article_id,
         author_id: author_id,
         permissions: permissions
       }) do
    if Repo.exists?(
         from(author in CMS.Model.Author,
           where: author.id == ^author_id and author.user_id == ^user_id
         )
       ) do
      Passport.validate_permissions(:article, permissions)
    else
      {:error, :permission_scope_mismatch}
    end
  end

  defp article_existing(_, _, _), do: {:error, :permission_scope_mismatch}

  defp persist_article(
         article_id,
         %CMS.Model.ArticleCoAuthor{id: id, author_id: author_id, revision: revision},
         permissions
       ) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    {count, _} =
      CMS.Model.ArticleCoAuthor
      |> where(
        [m],
        m.id == ^id and m.article_id == ^article_id and m.author_id == ^author_id and
          m.revision == ^revision
      )
      |> Repo.update_all(set: [permissions: permissions, updated_at: now], inc: [revision: 1])

    case count do
      1 -> {:ok, Repo.get!(CMS.Model.ArticleCoAuthor, id)}
      0 -> {:error, :permission_revision_conflict}
    end
  end

  defp require_transaction do
    if Repo.in_transaction?(), do: {:ok, :pass}, else: {:error, :transaction_required}
  end

  defp validate_removals(removals, scope) do
    Enum.reduce_while(removals, {:ok, :pass}, fn action, _acc ->
      case Passport.action(action) do
        {:ok, %{scope: ^scope, grantable: true}} -> {:cont, {:ok, :pass}}
        {:ok, %{scope: ^scope}} -> {:halt, {:error, :permission_not_grantable}}
        {:ok, _} -> {:halt, {:error, :permission_scope_mismatch}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp cascade_removals(existing, removals) do
    remaining = Map.drop(existing, removals)

    dependent =
      Enum.filter(remaining, fn {action, true} ->
        {:ok, metadata} = Passport.action(action)
        Enum.any?(metadata.requires, &(not Map.has_key?(remaining, &1)))
      end)
      |> Enum.map(&elem(&1, 0))

    if dependent == [], do: remaining, else: cascade_removals(remaining, dependent)
  end
end
