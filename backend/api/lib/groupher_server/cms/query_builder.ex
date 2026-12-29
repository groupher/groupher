defmodule GroupherServer.CMS.QueryBuilder do
  @moduledoc """
  为社区分页和默认推荐构造同一条分类条件。

      公开社区范围 -> 分类关联 -> 调用方排序或 Pagi
  """

  import Ecto.Query

  alias GroupherServer.CMS

  @doc "只接受社区分类。调用方负责授权、排序和分页。"
  @spec filter_pack(Ecto.Queryable.t(), map()) :: {:ok, Ecto.Query.t()} | {:error, term()}
  def filter_pack(queryable, filter) when is_map(filter) and map_size(filter) == 0 do
    {:ok, Ecto.Queryable.to_query(queryable)}
  end

  def filter_pack(queryable, %{category: slug} = filter)
      when is_binary(slug) and map_size(filter) == 1 do
    query =
      from(community in queryable,
        join: category in assoc(community, :categories),
        where: category.slug == ^slug
      )

    {:ok, query}
  end

  def filter_pack(_, _), do: {:error, CMS.ErrorCat.invalid_body("Unsupported Community filter")}
end
