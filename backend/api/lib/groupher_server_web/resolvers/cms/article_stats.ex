defmodule GroupherServerWeb.Resolvers.CMS.ArticleStats do
  @moduledoc """
  Exposes stable ArticleStats projections through GraphQL fields.

      GraphQL stats field -> this resolver -> CMS.ArticleStats facade
  """

  alias GroupherServer.CMS

  @doc "Reads viewer-authorized article statistics for a batch of inner IDs in one community and thread."
  def article_stats(
        _root,
        %{community: community, thread: thread, inner_ids: inner_ids},
        %{context: context}
      ) do
    case Map.get(context, :cur_user) do
      nil -> CMS.public_article_stats(community, thread, inner_ids)
      viewer -> CMS.article_stats_for_viewer(community, thread, inner_ids, viewer)
    end
  end
end
