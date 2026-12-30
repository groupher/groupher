defmodule GroupherServer.CMS.Gate.PassportAccess do
  @moduledoc """
  Ownership namespace for CMS Passport facts.

  Passport is shared authorization data, not a Gate child module. Scoped fact persistence and
  authorization seams live below this namespace while Gate only
  consumes the authorization result.

      API / Gate policy
        -> CMS.Gate.PassportAccess.Authorization
        -> Catalog / Store
        -> typed Passport facts
  """

  alias __MODULE__.{Authorization, Store}
  alias GroupherServer.{Auth, Passport}
  alias Passport.Scope.{Article, GlobalGrant}
  alias Auth.Actor

  @doc "Checks a Passport action against the supplied context."
  defdelegate check(user, action, context \\ %{}), to: Authorization
  @doc "Authorizes a review action through the Passport boundary."
  defdelegate authorize(user, action), to: Authorization
  @doc "Loads Community facts for one authenticated actor and canonical Community."
  defdelegate community_scope(actor, community), to: Store

  @doc "Loads the current review-read scopes from the canonical Passport rows."
  defdelegate review_scope_grants(actor), to: Store

  @doc "Reads normalized Community membership facts for one user and Community."
  defdelegate community_facts(user_id, community_id), to: Store

  @doc "Loads Article facts for one authenticated actor and canonical Article."
  defdelegate article_scope(actor, article), to: Store
  defdelegate article_scopes(actor, articles, global), to: Store

  @doc "在同一次读取中取得当前账号在文章及所属社区的三层权限事实。"
  defdelegate access_scopes(actor, community, article), to: Store

  @doc "Builds a row-level permission predicate after applying the credential's grant ceiling."
  def action_predicate(%Actor{} = actor, scope, action) do
    if Passport.credential_allows?(actor, scope, action, nil) do
      Store.action_predicate(actor.user.id, scope, action)
    else
      {:error, :invalid_scope}
    end
  end

  def action_predicate(%GroupherServer.Accounts.Model.User{} = user, scope, action) do
    action_predicate(%Actor{user: user}, scope, action)
  end

  def action_predicate(_, _, _), do: {:error, :invalid_scope}

  @doc "Checks actor-bound Global facts for one Article query Action."
  def scope_articles(query, actor, scope, action) do
    __MODULE__.Scope.articles(query, actor, scope, action)
  end

  @doc "Grants Community permissions under the caller's transaction."
  def grant_in_transaction(
        %GroupherServer.Accounts.Model.User{id: user_id},
        %__MODULE__.Scope.CommunityGrant{
          subject_id: user_id,
          community_id: community_id,
          member: %GroupherServer.CMS.Model.CommunityAdmin{revision: revision} = member
        },
        permissions,
        revision
      )
      when is_map(permissions) do
    Store.grant_community_in_transaction(user_id, community_id, member, permissions)
  end

  def grant_in_transaction(
        %GroupherServer.Accounts.Model.User{id: user_id},
        %GlobalGrant{subject_id: user_id, current: current},
        permissions,
        _revision
      )
      when is_map(permissions) do
    Passport.grant_global_in_transaction(user_id, current, permissions)
  end

  def grant_in_transaction(
        %GroupherServer.Accounts.Model.User{},
        %GlobalGrant{},
        _,
        _
      ) do
    {:error, :invalid_scope}
  end

  def grant_in_transaction(
        %GroupherServer.Accounts.Model.User{id: user_id},
        %__MODULE__.Scope.CommunityGrant{subject_id: user_id},
        permissions,
        _
      )
      when not is_map(permissions) do
    {:error, :invalid_scope}
  end

  def grant_in_transaction(
        %GroupherServer.Accounts.Model.User{id: user_id},
        %__MODULE__.Scope.CommunityGrant{subject_id: user_id},
        _,
        _
      ) do
    {:error, :permission_revision_conflict}
  end

  def grant_in_transaction(
        %GroupherServer.Accounts.Model.User{},
        %__MODULE__.Scope.CommunityGrant{},
        _,
        _
      ) do
    {:error, :invalid_scope}
  end

  def grant_in_transaction(
        %GroupherServer.Accounts.Model.User{id: user_id},
        %Article{actor_id: user_id, membership: nil},
        permissions,
        _
      )
      when is_map(permissions) do
    {:error, :article_membership_unavailable}
  end

  def grant_in_transaction(
        %GroupherServer.Accounts.Model.User{id: user_id},
        %__MODULE__.Scope.ArticleGrant{
          subject_id: user_id,
          article_id: article_id,
          member: %GroupherServer.CMS.Model.ArticleCoAuthor{revision: revision} = member
        },
        permissions,
        revision
      )
      when is_map(permissions) do
    Store.grant_article_in_transaction(user_id, article_id, member, permissions)
  end

  def grant_in_transaction(
        %GroupherServer.Accounts.Model.User{id: user_id},
        %__MODULE__.Scope.ArticleGrant{subject_id: user_id},
        permissions,
        _
      )
      when not is_map(permissions) do
    {:error, :invalid_scope}
  end

  def grant_in_transaction(
        %GroupherServer.Accounts.Model.User{id: user_id},
        %__MODULE__.Scope.ArticleGrant{
          subject_id: user_id,
          member: %GroupherServer.CMS.Model.ArticleCoAuthor{}
        },
        _,
        _
      ) do
    {:error, :permission_revision_conflict}
  end

  def grant_in_transaction(
        %GroupherServer.Accounts.Model.User{},
        %__MODULE__.Scope.ArticleGrant{},
        _,
        _
      ) do
    {:error, :invalid_scope}
  end

  def grant_in_transaction(%GroupherServer.Accounts.Model.User{}, %Article{}, _, _) do
    {:error, :invalid_scope}
  end

  def grant_in_transaction(_, _, _, _), do: {:error, :permission_revision_conflict}

  @doc "Revokes scoped Passport permissions under the caller's transaction."
  def revoke_in_transaction(
        %GroupherServer.Accounts.Model.User{id: user_id},
        %__MODULE__.Scope.CommunityGrant{
          subject_id: user_id,
          community_id: community_id,
          member: %GroupherServer.CMS.Model.CommunityAdmin{revision: revision} = member
        },
        removals,
        revision
      )
      when is_list(removals) do
    Store.revoke_community_in_transaction(user_id, community_id, member, removals)
  end

  def revoke_in_transaction(
        %GroupherServer.Accounts.Model.User{id: user_id},
        %GlobalGrant{subject_id: user_id, current: current},
        removals,
        _revision
      )
      when is_list(removals) do
    Passport.revoke_global_in_transaction(user_id, current, removals)
  end

  def revoke_in_transaction(
        %GroupherServer.Accounts.Model.User{},
        %GlobalGrant{},
        _,
        _
      ) do
    {:error, :invalid_scope}
  end

  def revoke_in_transaction(
        %GroupherServer.Accounts.Model.User{id: user_id},
        %__MODULE__.Scope.CommunityGrant{subject_id: user_id},
        removals,
        _
      )
      when not is_list(removals) do
    {:error, :invalid_scope}
  end

  def revoke_in_transaction(
        %GroupherServer.Accounts.Model.User{id: user_id},
        %__MODULE__.Scope.CommunityGrant{subject_id: user_id},
        _,
        _
      ) do
    {:error, :permission_revision_conflict}
  end

  def revoke_in_transaction(
        %GroupherServer.Accounts.Model.User{},
        %__MODULE__.Scope.CommunityGrant{},
        _,
        _
      ) do
    {:error, :invalid_scope}
  end

  def revoke_in_transaction(
        %GroupherServer.Accounts.Model.User{id: user_id},
        %__MODULE__.Scope.ArticleGrant{
          subject_id: user_id,
          article_id: article_id,
          member: %GroupherServer.CMS.Model.ArticleCoAuthor{revision: revision} = member
        },
        removals,
        revision
      )
      when is_list(removals) do
    Store.revoke_article_in_transaction(user_id, article_id, member, removals)
  end

  def revoke_in_transaction(
        %GroupherServer.Accounts.Model.User{id: user_id},
        %__MODULE__.Scope.ArticleGrant{subject_id: user_id},
        removals,
        _
      )
      when not is_list(removals) do
    {:error, :invalid_scope}
  end

  def revoke_in_transaction(
        %GroupherServer.Accounts.Model.User{id: user_id},
        %__MODULE__.Scope.ArticleGrant{
          subject_id: user_id,
          member: %GroupherServer.CMS.Model.ArticleCoAuthor{}
        },
        _,
        _
      ) do
    {:error, :permission_revision_conflict}
  end

  def revoke_in_transaction(
        %GroupherServer.Accounts.Model.User{},
        %__MODULE__.Scope.ArticleGrant{},
        _,
        _
      ) do
    {:error, :invalid_scope}
  end

  def revoke_in_transaction(
        %GroupherServer.Accounts.Model.User{id: user_id},
        %Article{actor_id: user_id, membership: nil},
        removals,
        _
      )
      when is_list(removals) do
    {:error, :article_membership_unavailable}
  end

  def revoke_in_transaction(%GroupherServer.Accounts.Model.User{}, %Article{}, _, _) do
    {:error, :invalid_scope}
  end

  def revoke_in_transaction(_, _, _, _), do: {:error, :permission_revision_conflict}
end
