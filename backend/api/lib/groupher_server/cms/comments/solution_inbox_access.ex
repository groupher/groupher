defmodule GroupherServer.CMS.Comments.SolutionInboxAccess do
  @moduledoc """
  核对原解答逻辑范围所属社区的读取版本。调用方已持有收件人锁。

      solution Match -> original Binding -> community version -> viewer Gate
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Repo}
  alias Accounts.Model.User
  alias CMS.Articles.CoAuthors.Query, as: CommunityVersions
  alias CMS.Gate.Context.Scope.Article, as: ArticleScopeContext
  alias CMS.Model.{Article, BindingInstance, Community, CommunityLifecycle}

  @doc "返回每份解答原范围依赖的版本，证据缺失整批拒绝。"
  def scope_versions(candidates) do
    ids = Enum.map(candidates, &elem(&1, 1).scope_ref) |> Enum.uniq()

    scopes =
      Repo.all(
        from(i in BindingInstance,
          join: c in Community,
          on: c.id == i.community_id and c.ref == i.community_ref,
          join: l in CommunityLifecycle,
          on: l.community_id == c.id,
          where: i.id in ^ids,
          select: {i.id, i.community_id, l.version}
        )
      )
      |> Map.new(fn {id, community, version} -> {id, {community, version}} end)

    with true <- map_size(scopes) == length(ids),
         versions = Map.new(Map.values(scopes)),
         {:ok, :current} <- CommunityVersions.verify_community_versions(versions) do
      {:ok,
       Map.new(candidates, fn {row, anchor, _} ->
         {community, version} = Map.fetch!(scopes, anchor.scope_ref)
         {row.notice_id, %{Integer.to_string(community) => version}}
       end)}
    else
      _ -> {:error, :unavailable}
    end
  end

  @doc "使用原范围实际文章确认当前收件人与原演员仍可被披露。"
  def visible(recipient, proofs) do
    actors = Enum.map(proofs, fn {_, proof} -> proof.actor_id end)
    targets = Enum.map(proofs, fn {_, proof} -> proof.match.target_ref end)
    scopes = Enum.map(proofs, fn {_, proof} -> proof.match.scope_ref end)

    users =
      Repo.all(
        from(u in User,
          where: u.id in ^Enum.uniq([recipient | actors]) and is_nil(u.interaction_detached_at)
        )
      )
      |> Map.new(&{&1.id, &1})

    with %User{} = viewer <- users[recipient],
         %Ecto.Query{} = query <-
           CMS.Gate.scope(Article, viewer, :read, ArticleScopeContext.public(:post)) do
      allowed =
        Repo.all(
          from(a in query,
            join: i in BindingInstance,
            on: i.article_id == a.id and i.community_id == as(:gate_community).id,
            where: a.id in ^targets and i.id in ^scopes and is_nil(i.closed_at),
            select: {i.id, a.id}
          )
        )
        |> MapSet.new()

      refs =
        for {ref, proof} <- proofs,
            Map.has_key?(users, proof.actor_id),
            MapSet.member?(allowed, {proof.match.scope_ref, proof.match.target_ref}),
            into: MapSet.new(),
            do: ref

      {:ok, refs}
    else
      nil -> {:ok, MapSet.new()}
      _ -> {:error, :unavailable}
    end
  end
end
