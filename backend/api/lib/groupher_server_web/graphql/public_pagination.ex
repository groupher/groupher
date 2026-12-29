defmodule GroupherServerWeb.GraphQL.PublicPagination do
  @moduledoc "分页输入 -> 社区配置 -> 查询。外部请求省略配置版本时，使用当前社区的分页配置。"
  alias GroupherServer.CMS

  @size 20
  @page 50
  @cursor 2048

  def valid?(%{offset: %{size: size} = offset} = input, article?) when map_size(input) == 1 do
    keys = if article?, do: [:size, :page, :config_revision], else: [:size, :page]

    size in 1..@size and Map.keys(offset) -- keys == [] and
      Map.get(offset, :page, 1) in 1..@page and
      is_integer(Map.get(offset, :config_revision, 0)) and
      Map.get(offset, :config_revision, 0) >= 0
  end

  def valid?(%{cursor: %{first: first} = cursor} = input, true) when map_size(input) == 1 do
    Map.keys(cursor) -- [:first, :after, :config_revision] == [] and first in 1..@size and
      is_binary(Map.get(cursor, :after, "")) and
      byte_size(Map.get(cursor, :after, "")) <= @cursor and
      is_integer(Map.get(cursor, :config_revision, 0)) and
      Map.get(cursor, :config_revision, 0) >= 0
  end

  def valid?(_, _), do: false

  def hints(article?) do
    size = %{min: 1, max: @size, required: true}
    offset = %{size: size, page: %{min: 1, max: @page}}

    if article? do
      %{
        only: [:offset, :cursor],
        offset: Map.put(offset, :config_revision, %{min: 0}),
        cursor: %{first: size, after: %{max: @cursor}, config_revision: %{min: 0}}
      }
    else
      %{only: [:offset], offset: Map.put(offset, :only, [:size, :page])}
    end
  end

  def article_page(%{context: %{public_operations: _}}, input, %{community: slug}) do
    with {:ok, pagi} <- resolve(input, slug), do: {:ok, pagi, [include_pinned: true]}
  end

  def article_page(_, input, _), do: {:ok, input, []}

  def resolve(%{context: %{public_operations: _}}, input, slug), do: resolve(input, slug)
  def resolve(_, input, _slug), do: {:ok, input}

  def resolve(nil, _slug), do: {:ok, nil}

  def resolve(input, slug) do
    [{branch, params}] = Map.to_list(input)

    if Map.has_key?(params, :config_revision) do
      {:ok, input}
    else
      with {:ok, %{config: config}} <- CMS.community_pagination_mode(slug) do
        {:ok, %{branch => Map.put(params, :config_revision, config.revision)}}
      end
    end
  end
end
