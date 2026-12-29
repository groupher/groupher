defmodule GroupherServer.CMS.Press.Projection do
  @moduledoc """
  Builds side-effect-free Press projections from already-authorized CMS data.

  Business position:

      Press.Query
        -> Press.Projection
        -> markdown / feed / manifest response
  """

  import Helper.Utils, only: [config: 2]

  alias GroupherServer.CMS
  alias CMS.FrontDesk

  @site_host config(:general, :site_host)
  @feed_fields ~w(identity locator title html digest published_at updated_at author community_tags)a

  @doc "从已授权的公开详情生成 Press 文章，保留原始发布版本与格式。"
  def article(community, thread, article) do
    with {:ok, public} <- content(community, thread, article, [:markdown | @feed_fields]) do
      path = canonical_path(public.locator, article.slug)

      public
      |> output(article, path)
      |> Map.merge(%{
        community_ref: community.slug,
        article_id: public.identity.id,
        canonical_path: path,
        canonical_origin: @site_host,
        subtitle: article.subtitle,
        markdown: public.markdown,
        visibility: "public"
      })
    end
  end

  @doc "Feed 与 manifest 只消费已生成的 HTML，无需 Markdown。"
  def feed_item(community, thread, article) do
    with {:ok, public} <- content(community, thread, article, @feed_fields) do
      path = canonical_path(public.locator, article.slug)
      public |> output(article, path) |> Map.put(:item_id, public.identity.id)
    end
  end

  defp output(public, article, path) do
    %{
      content_version: article.snapshot_id,
      thread: public.identity.thread,
      title: public.title,
      digest: public.digest,
      html: public.html,
      canonical_url: @site_host <> path,
      published_at: public.published_at,
      updated_at: article.public_updated_at || public.updated_at,
      author: author(public.author, article.author),
      tags: tags(public.community_tags, article.community_tags)
    }
  end

  defp content(community, thread, article, fields) do
    case FrontDesk.project(article, fields) do
      {:ok, %{locator: %{community: slug, thread: ^thread}}} = result
      when slug == community.slug ->
        result

      {:ok, _} ->
        {:error, CMS.ErrorCat.invalid_article_path()}

      {:error, _} = error ->
        error
    end
  end

  @doc "Builds one RSS feed projection."
  def feed(community, config, thread, items) do
    %{
      community: community(community),
      config: config(config),
      thread: thread,
      config_revision: config.revision,
      feed_revision: revision(items, config.revision),
      items: items
    }
  end

  @doc "Builds the stable public Community projection used by Press outputs."
  def community(community) do
    %{
      public_ref: community.slug,
      slug: community.slug,
      title: community.title,
      description: community.desc,
      locale: community.locale || "en",
      canonical_origin: @site_host,
      canonical_path: "/#{community.slug}"
    }
  end

  @doc "Builds the persisted Press config snapshot exposed in public outputs."
  def config(config) do
    Map.take(config, [
      :markdown_enabled,
      :feed_enabled,
      :feed_type,
      :feed_count,
      :feed_threads,
      :llms_enabled,
      :sitemap_enabled,
      :revision
    ])
  end

  @doc "Derives a stable revision from projected items and config revision."
  def revision(items, config_revision) do
    value =
      items
      |> Enum.map_join("|", &"#{&1.item_id}:#{&1.content_version}")
      |> then(&"#{config_revision}|#{&1}")

    :crypto.hash(:sha256, value) |> Base.encode16(case: :lower)
  end

  defp author(identity, %{user: user}), do: author(identity, user)

  defp author(%{login: login}, user) do
    %{login: login, name: user.nickname || login, avatar: user.avatar}
  end

  defp tags(projected, originals) do
    slugs = Map.new(originals, &{&1.id, &1.slug})
    Enum.map(projected, &%{slug: Map.fetch!(slugs, &1.id), title: &1.title})
  end

  defp canonical_path(%{community: community, thread: :doc, inner_id: inner_id}, slug) do
    suffix = if slug in [nil, ""], do: "", else: "/#{slug}"
    "/#{community}/doc/#{inner_id}#{suffix}"
  end

  defp canonical_path(%{community: community, thread: thread, inner_id: inner_id}, _) do
    "/#{community}/#{thread}/#{inner_id}"
  end
end
