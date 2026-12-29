defmodule GroupherServer.Accounts.Query.Dataloader do
  @moduledoc """
  Builds the Accounts Dataloader source and Context-owned association queries.

      caller -> GroupherServer.Accounts.Query.Dataloader -> result
  """

  alias GroupherServer.{CMS, Repo}
  alias Helper.QueryBuilder
  alias CMS.Model.CommunitySubscriber

  @doc "Returns the Accounts Ecto Dataloader source."
  @spec dataloader_source() :: Dataloader.Ecto.t()
  def dataloader_source, do: Dataloader.Ecto.new(Repo, query: &query/2)

  @doc """
  在订阅关系上过滤、排序和限量，返回关联声明的 CommunitySubscriber。
  其他关联直接使用原查询。
  """
  def query({"communities_subscribers", CommunitySubscriber}, %{filter: filter}) do
    QueryBuilder.filter_pack(CommunitySubscriber, filter)
  end

  def query(CommunitySubscriber, %{filter: filter}) do
    QueryBuilder.filter_pack(CommunitySubscriber, filter)
  end

  def query(queryable, _args), do: queryable
end
