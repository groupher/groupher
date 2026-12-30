defmodule GroupherServer.FrontDesk do
  @moduledoc """
  Cross-context lookup facade for public, management, and trusted internal
  community, user, article, and comment references.

  Callers use stable slugs/logins/article paths here instead of knowing whether
  a lookup is cached or delegated to Accounts/CMS. Domain-specific loading and
  authorization remain in the owning context.

  Business position:

      resolver / application service
        -> FrontDesk
        +--> Accounts facade for Users and cache revalidation
        +--> CMS facade for Communities, Articles, Comments, snapshots, and tags
        -> owning query and Gate contract
        -> typed resource result

  This facade standardizes cross-context resource references and read options;
  it does not replace domain-specific authorization or persistence ownership.
  """

  alias GroupherServer.Accounts

  @doc "从已授权的选定版本提取指定字段。"
  defdelegate project(source, fields), to: GroupherServer.CMS

  @doc "Loads a Community by id or public slug."
  def resolve_community(id) when is_integer(id), do: GroupherServer.CMS.resolve_community_ref(id)

  def resolve_community(slug) when is_binary(slug) do
    GroupherServer.CMS.resolve_community_ref(slug)
  end

  @doc "Loads a Community with an explicit mode and optional named view."
  def resolve_community(ref, opts) when is_list(opts) do
    GroupherServer.CMS.resolve_community_ref(ref, opts)
  end

  @doc """
  Reads a Community using the actor-aware public or management Gate contract.

  ## Examples

      FrontDesk.resolve_community(community_slug, actor, mode: :admin)
  """
  @spec resolve_community(term(), term(), keyword()) :: {:ok, struct()} | {:error, term()}
  def resolve_community(ref, actor, opts) do
    GroupherServer.CMS.resolve_community_ref(ref, actor, opts)
  end

  @doc "Loads a User through the shared User cache by id or public login."
  def resolve_user(login) when is_binary(login), do: Accounts.front_desk_user(login)
  def resolve_user(id) when is_integer(id), do: Accounts.front_desk_user(id)

  @doc """
  Loads a User with validated mode/view options through Accounts Query.

  ## Examples

      FrontDesk.resolve_user("alice", mode: :internal, view: :default)
  """
  def resolve_user(ref, opts) when is_list(opts), do: Accounts.front_desk_user(ref, opts)

  @doc "Loads the current User record directly from Accounts, bypassing cached state."
  def fresh_user(id) when is_integer(id), do: Accounts.front_desk_fresh_user(id)
  def fresh_user(login) when is_binary(login), do: Accounts.front_desk_fresh_user(login)

  @doc "Reloads one User from Accounts and refreshes its shared cache entry."
  @spec revalidate_user(String.t() | integer()) :: {:ok, struct()} | {:error, term()}
  defdelegate revalidate_user(ref), to: Accounts, as: :front_desk_revalidate_user

  @doc "Reloads several Users from Accounts and refreshes their shared cache entries."
  @spec revalidate_users([String.t() | integer()]) :: {:ok, [struct()]} | {:error, term()}
  defdelegate revalidate_users(refs), to: Accounts, as: :front_desk_revalidate_users

  @doc "Loads a comment from its public comment path."
  def comment(comment_path) when is_map(comment_path) do
    GroupherServer.CMS.front_desk_comment(comment_path)
  end

  def comment(comment_ref), do: GroupherServer.CMS.front_desk_comment(comment_ref)

  @doc "Loads a comment with an explicit mode/view or Article path and inner id."
  def comment(comment_ref, opts) when is_list(opts) do
    GroupherServer.CMS.front_desk_comment(comment_ref, opts)
  end

  def comment(comment_path, actor)
      when is_map(comment_path) and (is_map(actor) or is_nil(actor)) do
    GroupherServer.CMS.front_desk_comment(comment_path, actor)
  end

  @doc """
  Reads a Comment beneath its Article path with an explicit actor and read options.

  Use `view: :identity` when a command only needs the authorized Comment identity,
  thread, and request Community.

  ## Examples

      FrontDesk.comment(comment_path, actor, mode: :public, view: :default)
  """
  @spec comment(map(), term(), keyword()) :: {:ok, map()} | {:error, term()}
  def comment(comment_path, actor, opts)
      when is_map(comment_path) and (is_map(actor) or is_nil(actor)) do
    GroupherServer.CMS.front_desk_comment(comment_path, actor, opts)
  end

  @doc "读取单篇发布详情（含正文），或按输入顺序返回最多 100 个路径中公开可见的文章。"
  def article(refs) when is_list(refs) do
    GroupherServer.CMS.front_desk_article(refs)
  end

  def article(article_path) when is_map(article_path) do
    GroupherServer.CMS.front_desk_article(article_path)
  end

  def article(article_id) when is_binary(article_id) do
    GroupherServer.CMS.front_desk_article(article_id)
  end

  @doc """
  Reads an Article path or stable ID with explicit mode and Community context.

  A public path is Gate-scoped; stable ID reads require a Community unless the
  caller explicitly requests a trusted internal identity-only read.

  ## Examples

      FrontDesk.article(article_id, actor, community: community)
  """
  @spec article(term(), keyword()) :: {:ok, struct()} | {:error, term()}
  def article(article_ref, opts) when is_list(opts) do
    GroupherServer.CMS.front_desk_article(article_ref, opts)
  end

  def article(article_path, actor) do
    GroupherServer.CMS.front_desk_article(article_path, actor)
  end

  @doc """
  Reads an Article path using the actor-aware public or management Gate contract.

  ## Examples

      FrontDesk.article(article_path, actor, mode: :admin)
  """
  @spec article(map(), term(), keyword()) :: {:ok, struct()} | {:error, term()}
  def article(article_path, actor, opts) do
    GroupherServer.CMS.front_desk_article(article_path, actor, opts)
  end

  @doc "读取与 ArticleLite 列表一致的发布摘要，不读取正文。"
  def article_lite(ref), do: GroupherServer.CMS.front_desk_article_lite(ref)

  @doc "按读取选项或 actor 读取发布摘要。"
  def article_lite(ref, opts) when is_list(opts) do
    GroupherServer.CMS.front_desk_article_lite(ref, opts)
  end

  def article_lite(ref, actor), do: GroupherServer.CMS.front_desk_article_lite(ref, actor)

  @doc "按 actor 和读取模式读取发布摘要。"
  def article_lite(ref, actor, opts) do
    GroupherServer.CMS.front_desk_article_lite(ref, actor, opts)
  end

  @doc "Reads an explicitly selected Article Snapshot through the CMS FrontDesk."
  def article_snapshot(article_id, snapshot_id, community, actor, opts \\ []) do
    GroupherServer.CMS.resolve_article_snapshot_ref(
      article_id,
      snapshot_id,
      community,
      actor,
      opts
    )
  end

  @doc "Reads an explicitly selected Article WorkingCopy through the CMS FrontDesk."
  def article_working_copy(article_id, working_copy_id, community, actor, opts \\ []) do
    GroupherServer.CMS.front_desk_article_working_copy(
      article_id,
      working_copy_id,
      community,
      actor,
      opts
    )
  end

  @doc "Returns the author of an Article or Comment."
  def article_author(resource), do: GroupherServer.CMS.front_desk_article_author(resource)

  @doc "Returns the parent Article through the Comment's explicit request Community context."
  def article_of(comment), do: GroupherServer.CMS.article_of(comment)

  @doc "Returns the canonical thread of an Article or Comment."
  def thread_of(resource), do: GroupherServer.CMS.front_desk_thread_of(resource)

  @doc "Reads one Community Tag by id."
  def community_tag(id), do: GroupherServer.CMS.front_desk_community_tag(id)

  @doc "Reads one Community Tag Group by id."
  def community_tag_group(id), do: GroupherServer.CMS.front_desk_community_tag_group(id)
end
