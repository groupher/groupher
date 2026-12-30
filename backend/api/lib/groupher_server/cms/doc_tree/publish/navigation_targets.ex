defmodule GroupherServer.CMS.DocTree.Publish.NavigationTargets do
  @moduledoc """
  校验导入生成的站内文档地址。当前集合使用完整候选树，其他集合只认有效公开位置。

      待发布导航 -> 解析目标集合与节点 -> 核对候选树或外部公开位置
  """

  import Ecto.Query

  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{Article, Community, DocsCollection, DocsTreeNode}

  @doc "对发生变化的导航批量核对目标，不把链接目标自动加入队列。"
  def verify(community, target, selected) do
    addresses =
      for %{type: type, href: href} <- selected,
          type in [:pin, :link],
          address <- List.wrap(address(href)),
          do: address

    case addresses do
      [] -> {:ok, :pass}
      refs -> verify_addresses(community, target, refs)
    end
  rescue
    ArgumentError -> {:error, :docs_navigation_target_missing}
  end

  defp address(href) do
    case URI.parse(href) do
      %URI{host: nil, scheme: nil, path: path, query: query} when is_binary(query) ->
        case {String.split(path, "/"), URI.decode_query(query)} do
          {["", site, "doc"], %{"collection" => slug, "node" => node}} ->
            {URI.decode(site), slug, node}

          _ ->
            nil
        end

      _ ->
        nil
    end
  end

  defp verify_addresses(community, target, refs) do
    collection = Repo.get!(DocsCollection, community.docs_collection_id)
    local = {community.slug, collection.slug}
    {ours, remote} = Enum.split_with(refs, fn {site, slug, _} -> {site, slug} == local end)

    pages =
      for %{type: :page, node_id: id, hidden: false} <- target, into: MapSet.new(), do: id

    visible = public_positions(remote)

    if Enum.all?(ours, &MapSet.member?(pages, elem(&1, 2))) and
         Enum.all?(remote, &MapSet.member?(visible, &1)) do
      {:ok, :pass}
    else
      {:error, :docs_navigation_target_missing}
    end
  end

  defp public_positions([]), do: MapSet.new()

  defp public_positions(refs) do
    ids = Enum.map(refs, &elem(&1, 2))

    Article
    |> CMS.Gate.scope(nil, :read, CMS.Gate.Context.Scope.Doc.public())
    |> join(:inner, [a, gate_article_binding: b], n in DocsTreeNode,
      on: n.doc_id == a.id and n.community_id == b.community_id
    )
    |> join(:inner, [_, ..., n], c in DocsCollection,
      on: c.id == n.collection_id and c.community_id == n.community_id
    )
    |> join(:inner, [_, ..., n, _], site in Community, on: site.id == n.community_id)
    |> where(
      [_, ..., n, c, _],
      n.stage == :public and n.type == :page and not n.hidden and
        n.node_id in ^ids and is_nil(c.archived_at)
    )
    |> select([_, ..., n, c, site], {site.slug, c.slug, n.node_id})
    |> Repo.all()
    |> MapSet.new()
  end
end
