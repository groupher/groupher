defmodule GroupherServer.CMS.DocTree.Publish.SelectPublic do
  @moduledoc """
  Selects a checked Queue Snapshot as the Doc's ArticlePublic in a Release transaction.

      admitted Release -> site and Queue locks -> Doc / Q / Snapshot -> ArticlePublic

  The enclosing Release owns Gate, Lifecycle, numbering, directory, review,
  stats, mentions, effects, Receipt and rollback. This step cannot publish a
  standalone Doc or commit independently.
  """

  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Repo}
  alias Accounts.Model.User
  alias CMS.Articles.Public
  alias CMS.Model.ArticlePublic

  @doc "在已锁定文章范围内批量核对公开头和候选正文，再统一选版。"
  def batch_select([], _actor, _now), do: {:ok, []}

  def batch_select(resources, %User{} = actor, now) do
    ids = Enum.map(resources, & &1.row.article.id)

    heads =
      Repo.all(
        from(p in ArticlePublic,
          where: p.article_id in ^ids,
          order_by: p.article_id,
          lock: "FOR UPDATE"
        )
      )
      |> Map.new(&{&1.article_id, &1})

    prepared = Enum.map(resources, &%{&1 | previous: heads[&1.row.article.id]})

    with {:ok, publics} <- Public.select_snapshots(prepared, actor, now),
         true <- length(publics) == length(prepared),
         pairs = Enum.zip(prepared, publics),
         true <-
           Enum.all?(pairs, fn {r, p} ->
             p.article_id == r.row.article.id and p.snapshot_id == r.snapshot.id
           end) do
      {:ok, pairs}
    else
      false -> {:error, :public_conflict}
      {:error, _} = error -> error
    end
  end
end
