defmodule GroupherServer.CMS.Gate.Access.PostComment do
  @moduledoc """
  Loads the locked Post and its requested binding for a top-level discussion.

      A-scoped admission -> canonical facts -> write and review policies -> Comment context
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Repo}
  alias Accounts.Model.User
  alias CMS.Gate.{Context.Access, ErrorCat}
  alias CMS.Gate.Access.Policy

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticleBindingTrash,
    ArticleLifecycle,
    ArticlePublic,
    ArticleReviewBlock,
    Community,
    CommunityLifecycle,
    PostState
  }

  @doc "Checks Post discussion policy once the caller owns A and the shared Article admission."
  def load(%User{} = actor, article_id, community_id) do
    restrictions =
      from(r in ArticleReviewBlock, where: r.article_id == ^article_id and is_nil(r.resolved_at))

    platform = where(restrictions, [r], is_nil(r.community_id))
    site = where(restrictions, [r], r.community_id == ^community_id)

    facts =
      from(p in Article,
        join: c in Community,
        on: c.id == ^community_id,
        join: cl in CommunityLifecycle,
        on: cl.community_id == c.id,
        left_join: b in ArticleBinding,
        on: b.article_id == p.id and b.community_id == c.id,
        left_join: al in ArticleLifecycle,
        on: al.article_id == p.id,
        join: author in assoc(p, :author),
        left_join: trash in ArticleBindingTrash,
        on: trash.binding_id == b.id,
        left_join: head in ArticlePublic,
        on: head.article_id == p.id,
        left_join: state in PostState,
        on: state.article_id == p.id,
        where: p.id == ^article_id,
        select: %{
          article:
            struct(p, [
              :id,
              :thread,
              :author_id,
              :visibility,
              :visibility_community_id,
              :comments_locked,
              :active_at,
              :inserted_at
            ]),
          community: struct(c, [:id, :slug, :user_id]),
          binding: struct(b, [:id, :inner_id, :thread, :community_id, :article_id]),
          article_lifecycle: struct(al, [:id, :article_id, :state]),
          community_lifecycle: struct(cl, [:id, :community_id, :state]),
          author_id: author.user_id,
          visible?: not is_nil(head.article_id) and is_nil(trash.id),
          question?: state.cat == :qa,
          platform_review?: exists(subquery(platform)),
          community_review?: exists(subquery(site))
        }
      )

    authorize(actor, Repo.one(facts))
  end

  defp authorize(
         actor,
         %{
           article: %Article{thread: :post},
           binding: %ArticleBinding{thread: :post},
           article_lifecycle: %ArticleLifecycle{}
         } = facts
       ) do
    scopes = if facts.platform_review?, do: ["platform"], else: []

    scopes =
      if facts.community_review?, do: ["community:#{facts.community.id}" | scopes], else: scopes

    community = %{facts.community | lifecycle: facts.community_lifecycle}
    author = %CMS.Model.Author{user_id: facts.author_id, user: %User{id: facts.author_id}}
    article = %{facts.article | community: community, author: author}

    policy = %Access.Article{
      article: article,
      community: community,
      community_lifecycle: facts.community_lifecycle,
      article_lifecycle: facts.article_lifecycle,
      review_restricted?: scopes != [],
      review_scope_keys: scopes
    }

    with {:ok, policy} <- review_passport(actor, facts.author_id, policy),
         {:ok, :pass} <- Policy.article(actor, :create_comment, policy),
         true <- facts.visible? and is_integer(facts.binding.inner_id) do
      {:ok,
       %Access.PostComment{
         article: article,
         community: community,
         binding: facts.binding,
         question?: facts.question? == true
       }}
    else
      false -> {:error, ErrorCat.permission_denied()}
      {:error, _} = error -> error
    end
  end

  defp authorize(_actor, %{article: %Article{thread: :post}, binding: nil}) do
    {:error, ErrorCat.lifecycle_not_found(%{missing: :article_binding})}
  end

  defp authorize(_actor, %{
         article: %Article{thread: :post},
         binding: %ArticleBinding{thread: :post},
         article_lifecycle: nil
       }) do
    {:error, ErrorCat.lifecycle_not_found()}
  end

  defp authorize(_actor, nil), do: {:error, ErrorCat.resource_not_found()}
  defp authorize(_actor, _facts), do: {:error, ErrorCat.gate_resource_mismatch()}

  defp review_passport(actor, _owner, %{article: %{visibility: :admins_only}} = policy) do
    load_passport(actor, policy)
  end

  defp review_passport(%User{id: owner}, owner, policy), do: {:ok, policy}
  defp review_passport(_actor, _owner, %{review_restricted?: false} = policy), do: {:ok, policy}

  defp review_passport(actor, _owner, policy), do: load_passport(actor, policy)

  defp load_passport(actor, policy) do
    case CMS.Gate.PassportAccess.access_scopes(actor, policy.community, policy.article) do
      {:ok, scopes} ->
        {:ok,
         %{
           policy
           | passport_global_scope: scopes.global,
             community_passport_scope: scopes.community,
             article_passport_scope: scopes.article
         }}

      {:error, _} ->
        {:error, ErrorCat.permission_denied()}
    end
  end
end
