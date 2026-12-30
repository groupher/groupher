defmodule GroupherServer.CMS.Gate.Access.Load do
  @moduledoc """
  Stable internal Facade. Infrastructure access belongs to the delegated Owner.

      caller -> GroupherServer.CMS.Gate.Access.Load -> result
  """

  @doc "Loads binding-scoped policy facts under the caller's admission lock."
  defdelegate article_in_community(actor, community, thread, article, mode),
    to: GroupherServer.CMS.Gate.Access.Load.Query

  @doc "Loads Comment and parent facts under the caller's admission locks."
  defdelegate comment(actor, community, thread, article, comment, mode),
    to: GroupherServer.CMS.Gate.Access.Load.Query

  @doc "Delegates actor-scoped article_in_community/4 to the owning implementation."
  defdelegate article_in_community(actor, community, thread, article),
    to: GroupherServer.CMS.Gate.Access.Load.Query

  @doc "Delegates actor-scoped article/4 to the owning implementation."
  defdelegate article(actor, community, thread, article),
    to: GroupherServer.CMS.Gate.Access.Load.Query

  @doc "Builds Article authorization facts without requiring an ArticleBinding."
  defdelegate article_author_management(actor, article, mode),
    to: GroupherServer.CMS.Gate.Access.Load.Query

  @doc "Delegates actor-scoped comment/5 to the owning implementation."
  defdelegate comment(actor, community, thread, article, comment),
    to: GroupherServer.CMS.Gate.Access.Load.Query

  @doc "Delegates community/2 to the owning implementation."
  defdelegate community(arg1, arg2), to: GroupherServer.CMS.Gate.Access.Load.Query

  @doc "Builds Community context from facts locked by the caller."
  defdelegate community_snapshot(actor, community), to: GroupherServer.CMS.Gate.Access.Load.Query

  @doc "批量构造同一集合内的 Doc 访问事实。"
  defdelegate doc_sites(actor, community, ids, locked),
    to: GroupherServer.CMS.Gate.Access.Load.Query

  @doc "Builds stable Doc site context from already locked facts."
  defdelegate doc_site_snapshot(actor, community, article),
    to: GroupherServer.CMS.Gate.Access.Load.Query
end
