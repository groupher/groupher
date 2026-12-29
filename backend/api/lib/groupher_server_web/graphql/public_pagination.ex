defmodule GroupherServerWeb.GraphQL.PublicPagination do
  @moduledoc "分页输入 -> 社区配置 -> 查询。外部请求省略配置版本时，使用当前社区的分页配置。"
  alias GroupherServer.CMS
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
