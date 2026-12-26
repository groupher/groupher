defmodule GroupherServerWeb.Resolvers.CMS.ArtimentMentions do
  @moduledoc """
  公开关系查询使用相同的社区定位和分页边界。

      GraphQL -> CMS.mention_page -> FrontDesk
  """

  alias GroupherServer.CMS

  @doc "读取可见出边。"
  def mentions(_root, %{community: community, source: source} = args, _info) do
    CMS.mention_page(
      community,
      :outgoing,
      source,
      Map.get(args, :after),
      Map.get(args, :first, 20)
    )
  end

  @doc "读取可见入边。"
  def mentioned_by(_root, %{community: community, target: target} = args, _info) do
    CMS.mention_page(
      community,
      :incoming,
      target,
      Map.get(args, :after),
      Map.get(args, :first, 20)
    )
  end

  @doc "读取焦点直接相邻的关系。"
  def mentions_graph(_root, %{community: community, focus: focus} = args, _info) do
    CMS.mention_page(community, :graph, focus, Map.get(args, :after), Map.get(args, :first, 20))
  end

  @doc "读取父资源下有可见关系的评论。"
  def mentions_graph_article_comments(_root, %{community: community, focus: focus} = args, _info) do
    CMS.mention_page(
      community,
      :comments,
      focus,
      Map.get(args, :after),
      Map.get(args, :first, 20)
    )
  end
end
