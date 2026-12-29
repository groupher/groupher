defmodule GroupherServer.CMS.Gate.Scope.Ticket do
  @moduledoc """
  Applies Community membership, Ticket visibility and actor policy to read queries.

      Ticket query + typed context + actor
        -> Ticket Gate policy
        -> Community-scoped public or internal result
  """

  import Ecto.Query

  alias GroupherServer.{CMS, Passport}
  alias Passport.GateAction, as: Action
  alias CMS.Gate.Context.Scope.Ticket, as: TicketContext
  alias CMS.Gate.ErrorCat

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticleLifecycle,
    ArticlePublic,
    Community
  }

  @actions [:read, :list]

  @doc "Applies Community, visibility, and actor admission to a Ticket query."
  def scope(%Ecto.Query{} = query, actor, action, %TicketContext{} = context)
      when action in @actions do
    case context.visibility do
      :public ->
        {:ok, public_scope(query, context, nil)}

      :subscription
      when action == :read and is_struct(actor, GroupherServer.Accounts.Model.User) ->
        {:ok, public_scope(query, context, actor)}

      :internal ->
        internal_scope(query, actor, context)

      _ ->
        {:error, ErrorCat.scope_context_missing()}
    end
  end

  def scope(_query, _actor, _action, _context), do: {:error, ErrorCat.scope_context_missing()}

  defp public_scope(query, %TicketContext{community_id: community_id}, viewer) do
    public_articles =
      from(article in Article, where: article.thread == :ticket)
      |> CMS.Gate.Scope.Article.public_identity(:ticket)
      |> CMS.Gate.Scope.CommunityChain.community_actor(:public, viewer)
      |> where([gate_community: community], community.id == ^community_id)
      |> select([article], article.id)

    query = from(state in query, as: :ticket_state)

    query
    |> join(:inner, [ticket_state: state], binding in ArticleBinding,
      on: binding.id == state.article_binding_id and binding.community_id == ^community_id,
      as: :ticket_binding
    )
    |> join(:inner, [ticket_state: state], article in Article,
      on: article.id == state.article_id and article.thread == :ticket,
      as: :ticket_article
    )
    |> join(:inner, [ticket_article: article], lifecycle in ArticleLifecycle,
      on: lifecycle.article_id == article.id and lifecycle.thread == :ticket,
      as: :ticket_lifecycle
    )
    |> join(:inner, [ticket_article: article], public in ArticlePublic,
      on: public.article_id == article.id,
      as: :ticket_public
    )
    |> where(
      [ticket_state: state],
      state.type == :user and as(:ticket_lifecycle).state == :published
    )
    |> where([ticket_state: state], state.article_id in subquery(public_articles))
  end

  defp internal_scope(query, actor, %TicketContext{} = context) do
    with {:ok, passport_predicate} <-
           CMS.Gate.PassportAccess.action_predicate(
             actor,
             {:community, context.community_id},
             Action.ticket_read_internal()
           ) do
      community_identity =
        dynamic(
          [],
          exists(
            subquery(
              from(community in Community,
                where:
                  community.id == ^context.community_id and
                    community.slug == ^context.community_slug,
                select: 1
              )
            )
          )
        )

      query = from(state in query, as: :ticket_state)

      {:ok,
       query
       |> join(:inner, [ticket_state: state], binding in ArticleBinding,
         on:
           binding.id == state.article_binding_id and
             binding.community_id == ^context.community_id,
         as: :ticket_binding
       )
       |> join(:inner, [ticket_state: state], article in Article,
         on: article.id == state.article_id and article.thread == :ticket,
         as: :ticket_article
       )
       |> where(^community_identity)
       |> where(exists(subquery(passport_predicate)))}
    else
      {:error, reason}
      when reason in [:unknown_action, :permission_scope_mismatch, :invalid_scope] ->
        {:error, ErrorCat.permission_denied()}

      {:error, _reason} = error ->
        error
    end
  end
end
