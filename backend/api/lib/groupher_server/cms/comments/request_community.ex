defmodule GroupherServer.CMS.Comments.RequestCommunity do
  @moduledoc """
  Resolves Comment operations through a current Article binding.

  Public paths supply the Community. Pathless operations use a unique current
  binding; an Article shared by multiple Communities still requires a path.

      Comment request path -> current ArticleBinding -> Community -> Gate
  """

  alias GroupherServer.CMS
  alias CMS.Model.{ArticleBinding, Comment, Community}

  @doc "Resolves the current Community from the Comment request path or its unique Article binding."
  def resolve(comment, opts \\ [])

  def resolve(%Comment{request_community_slug: slug} = comment, opts) when is_binary(slug) do
    with {:ok, community} <- CMS.FrontDesk.community(slug, Keyword.put(opts, :mode, :internal)),
         {:ok, _binding} <- CMS.Articles.Bindings.fetch_binding(comment.article_id, community.id) do
      {:ok, community}
    end
  end

  def resolve(%Comment{thread: :doc} = comment, _opts) do
    case CMS.Articles.Bindings.all(comment) do
      {:ok, [%ArticleBinding{community: %Community{} = community}]} -> {:ok, community}
      _ -> {:error, CMS.Gate.ErrorCat.scope_context_missing()}
    end
  end

  def resolve(%Comment{} = comment, _opts) do
    case CMS.Articles.Bindings.all(comment) do
      {:ok, [%ArticleBinding{community: %Community{} = community}]} -> {:ok, community}
      _ -> {:error, CMS.Gate.ErrorCat.scope_context_missing()}
    end
  end

  @doc "Constructs a public discussion context; unknown Community paths fail closed."
  def scope_context(thread, community_slug) do
    community_id =
      case CMS.FrontDesk.community(community_slug, mode: :internal) do
        {:ok, community} -> community.id
        _ -> -1
      end

    CMS.Gate.Context.Scope.Comment.for_thread(thread, community_id: community_id)
  end
end
