defmodule GroupherServer.CMS.Communities.Search do
  @moduledoc """
  社区目录检索按稳定引用收缩。资源自身的生命周期由 Gate 校验。

      社区授权 -> Gate.scope -> 目录条件 -> 建议或分页
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo, Search}
  alias CMS.Communities.Query
  alias CMS.Model.Community
  alias CMS.SearchArtiments.Structured

  @fields %{
    title: %{
      type: :text,
      ops: [:contains, :prefix],
      nullable: false,
      source: {:field, :gate_community, :title}
    },
    slug: %{
      type: :text,
      ops: [:contains, :prefix],
      nullable: false,
      source: {:field, :gate_community, :slug}
    }
  }
  @specification %{
    resource: :community,
    suggest: true,
    modes: [:offset],
    keywords: [:title, :slug],
    fields: @fields,
    schema: Community,
    sorts: [id: :desc],
    default_sort: {:id, :desc}
  }

  @doc "社区资源独立于社区内部的内容分支。"
  def search_resources, do: [@specification, Structured.specification()]

  @doc "只发现当前可见社区。"
  def search_capabilities(%Search.Ctx{purpose: :global_search, entry: entry, communities: refs})
      when (entry in [:global, :suggest] or
              (is_tuple(entry) and tuple_size(entry) == 2 and elem(entry, 0) == :list)) and
             is_list(refs) do
    fields = Map.new(@fields, fn {field, spec} -> {field, spec.ops} end)

    query =
      from(c in Query.public_query(),
        left_join: dashboard in assoc(c, :dashboard),
        where: c.ref in ^refs,
        select: {c.ref, dashboard.enable}
      )

    visible = Repo.all(query)

    scopes =
      for {ref, _} <- visible, entry in [:global, :suggest] do
        %{community: ref, selectors: %{}, fields: fields, sorts: @specification.sorts}
      end

    {:ok, %{community: scopes, artiment: Structured.scopes(visible)}}
  end

  def search_capabilities(_), do: {:ok, %{community: []}}

  @doc "执行社区目录分页。"
  def search(%{resource: :artiment} = query, ctx, pagi), do: Structured.run(query, ctx, pagi)
  def search(query, ctx, pagi), do: execute(query, ctx, pagi)

  @doc "按稳定社区范围返回轻量建议。"
  def suggest(%{resource: :artiment} = query, ctx), do: Structured.run(query, ctx, :suggest)
  def suggest(query, ctx), do: execute(query, ctx, :suggest)

  defp execute(
         %{resource: :community, scopes: scopes} = query,
         %Search.Ctx{purpose: :global_search} = ctx,
         paging
       ) do
    refs = Enum.map(scopes, & &1.community)

    if refs -- ctx.communities == [] do
      base =
        from(c in Query.public_query(),
          where: c.ref in ^refs,
          select: map(c, [:id, :ref, :slug, :title, :logo])
        )

      Search.direct(base, query, ctx, paging, @specification)
    else
      {:error, :capability_unavailable}
    end
  end

  defp execute(_, _, _), do: {:error, :capability_unavailable}
end
