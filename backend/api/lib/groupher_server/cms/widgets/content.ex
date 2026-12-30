defmodule GroupherServer.CMS.Widgets.Content do
  @moduledoc """
  Projects one installation's public CMS content into bounded Widget cards.

      enabled community -> anonymous CMS list or published tree -> Widget view
  """
  alias GroupherServer.{CMS, Repo}
  alias CMS.Dashboard.PagiMode

  @views [:post, :kanban, :changelog, :doc]
  @limit 5

  def bootstrap(community) do
    views = enabled_views(community)

    with {:ok, view} <- read(community, List.first(views)) do
      {:ok,
       %{
         community: Map.take(community, [:slug, :title, :logo]),
         views: Enum.map(views, &Atom.to_string/1),
         content: view
       }}
    end
  end

  def view(community, view) do
    if view in enabled_views(community) do
      read(community, view)
    else
      {:error, CMS.Articles.ErrorCat.thread_not_visible()}
    end
  end

  defp enabled_views(community) do
    dashboard = Repo.preload(community, :dashboard).dashboard
    enable = (dashboard && dashboard.enable) || CMS.Model.Embeds.Dashboard.Enable.default()
    Enum.filter(@views, &(Map.get(enable, &1) == true))
  end

  defp read(_community, nil), do: {:ok, nil}

  defp read(community, view) do
    with {:ok, items} <- items(community, view) do
      {:ok,
       %{
         view: Atom.to_string(view),
         items: items,
         view_all_url: absolute("/#{community.slug}/#{view}")
       }}
    end
  end

  defp items(community, view) when view in [:post, :changelog] do
    with {:ok, %{config: config}} <- PagiMode.for_community(community.slug),
         {:ok, page} <- CMS.Articles.page(view, %{community: community.slug}, position(config)) do
      cards =
        (page.pinned_entries ++ page.entries)
        |> Enum.take(@limit)
        |> Enum.map(&card(&1, community, view))

      {:ok, cards}
    end
  end

  defp items(community, :kanban) do
    with {:ok, columns} <-
           CMS.Tickets.grouped_public(community, %{offset: %{page: 1, size: @limit}}) do
      cards =
        for status <- [:todo, :wip, :done], ticket <- columns[status].entries do
          Map.put(card(ticket, community, :ticket), :group, Atom.to_string(status))
        end

      {:ok, cards}
    end
  end

  defp items(community, :doc) do
    with {:ok, site} <- CMS.Docs.Collections.default(community),
         {:ok, %{tabs: tabs}} <- CMS.DocTree.read_public(site) do
      items = tabs |> doc_items(0) |> Enum.take(30)
      {:ok, items}
    end
  end

  defp position(%{api: :offset, revision: revision}) do
    %{offset: %{size: @limit, page: 1, config_revision: revision}}
  end

  defp position(%{api: :cursor, revision: revision}) do
    %{cursor: %{first: @limit, config_revision: revision}}
  end

  defp card(item, community, thread) do
    %{
      id: item.id,
      inner_id: item.inner_id,
      title: item.title,
      summary: item.digest,
      published_at: Map.get(item, :published_at),
      url: absolute("/#{community.slug}/#{thread}/#{item.inner_id}")
    }
  end

  defp doc_items(_nodes, depth) when depth > 4, do: []

  defp doc_items(nodes, depth) do
    Stream.flat_map(nodes, fn node ->
      children =
        Map.get(node, :pins, []) ++ Map.get(node, :groups, []) ++ Map.get(node, :pages, [])

      item = %{id: node.id, title: node.title, depth: depth, url: absolute(node[:href])}
      Stream.concat([item], doc_items(children, depth + 1))
    end)
  end

  def post_url(slug, inner_id), do: absolute("/#{slug}/post/#{inner_id}")

  defp absolute(nil), do: nil

  defp absolute(path) do
    base = Application.fetch_env!(:groupher_server, :widget_site_origin)

    case URI.new(path) do
      {:ok, uri} ->
        case URI.merge(base, uri) do
          %URI{scheme: scheme, host: host} = url
          when scheme in ["https", "http"] and is_binary(host) ->
            URI.to_string(url)

          _ ->
            nil
        end

      {:error, _} ->
        nil
    end
  end
end
