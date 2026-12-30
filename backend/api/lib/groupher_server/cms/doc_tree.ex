defmodule GroupherServer.CMS.DocTree do
  @moduledoc """
  Public navigation facade for the branch-free Docs site.

      public reader -> DocTree.Query -> current published navigation and ArticlePublic

  Workspace and publication commands have explicit Gate and Receipt boundaries.
  """
  @doc "Reads the currently visible published site navigation."
  defdelegate read_public(community, actor \\ nil), to: GroupherServer.CMS.DocTree.Query

  @doc "按集合及逻辑节点定位公开 Page。"
  defdelegate read_public_node(community, node_id, actor \\ nil),
    to: GroupherServer.CMS.DocTree.Query
end
