defmodule GroupherServer.Search.TopicIndex do
  @moduledoc """
  核对话题触发时的选版和来源修订。缺证时等待，禁止使用后续版本推断。

      原选版与来源修订 -> 索引证据 -> 话题匹配或等待
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo, Search}
  alias CMS.Model.{ArticleBody, ArticleSnapshot, SearchRevisionStep}
  alias Search.Model.Document

  @doc "复用文章检索词法，返回原版本命中和索引证据。"
  def match(
        %{article_revision: article, binding_revision: binding, resource_revision: revision} =
          resource,
        current_snapshot,
        text
      )
      when is_integer(article) and article > 0 and is_integer(binding) and binding > 0 and
             revision == article do
    with version when is_binary(version) <- Search.OwnedArtiments.version(),
         {title, body, watermark} <- Repo.one(source(resource, current_snapshot)),
         {:ok, hit} <- hits(resource, title, body, text),
         ^version <- Search.OwnedArtiments.version() do
      {:ok,
       {hit,
        %{
          index_version: version,
          article_revision: article,
          binding_revision: binding,
          resource_revision: revision,
          body_hash: body_hash(title, body),
          index_watermark: watermark
        }}}
    else
      _ -> :not_ready
    end
  rescue
    _ in [Postgrex.Error, DBConnection.ConnectionError] -> {:error, :source_unavailable}
  end

  def match(_, _, _), do: :not_ready

  @doc false
  def body_hash(title, body) do
    :crypto.hash(:sha256, :erlang.term_to_binary({title, body})) |> Base.encode16(case: :lower)
  end

  @doc "私有话题只在本次授权的原快照上执行词法判断，不读取或写入公共索引。"
  def private_match(resource, %{title: title, body: body}, text) do
    hits(resource, title, body, text)
  rescue
    _ in [Postgrex.Error, DBConnection.ConnectionError] -> {:error, :source_unavailable}
  end

  defp source(resource, current_snapshot) do
    from(d in Document,
      join: step in SearchRevisionStep,
      on: step.target_type == :article and step.target_ref == d.resource_ref,
      join: binding in SearchRevisionStep,
      on: binding.target_type == :binding and binding.scope_ref == d.scope_ref,
      join: snapshot in ArticleSnapshot,
      on: snapshot.id == step.snapshot_id and snapshot.article_id == d.article_id,
      join: body in ArticleBody,
      on: body.id == snapshot.body_id and body.article_id == d.article_id,
      where: d.type == :article and d.thread == :post and d.state == :active,
      where: d.article_id == ^resource.article_id and d.scope_ref == ^resource.scope_ref,
      where: d.community_ref == ^resource.community_ref and d.snapshot_id == ^current_snapshot,
      where:
        d.article_revision >= ^resource.article_revision and
          d.binding_revision == ^resource.binding_revision,
      where: step.article_id == d.article_id and step.thread == :post and step.state == :live,
      where:
        step.revision == ^resource.article_revision and step.snapshot_id == ^resource.snapshot_id,
      where:
        binding.article_id == d.article_id and binding.thread == :post and binding.state == :live,
      where: binding.revision == ^resource.binding_revision,
      select: {snapshot.title, body.plain_text, d.article_revision}
    )
  end

  defp hits(resource, title, body, text) do
    with {:ok, row} <-
           Document.prepare(
             Map.merge(
               Map.take(resource, [
                 :type,
                 :thread,
                 :article_id,
                 :community_ref,
                 :scope_ref,
                 :snapshot_id,
                 :article_revision,
                 :binding_revision,
                 :resource_revision
               ]),
               %{
                 resource_ref: resource.article_id,
                 state: :active,
                 title: title,
                 plain_text: body
               }
             )
           ) do
      base =
        from(s in ArticleSnapshot,
          where: s.id == ^resource.snapshot_id and s.article_id == ^resource.article_id,
          select: %{title: type(^row.title, :string), body: type(^row.plain_text, :string)}
        )

      {:ok, Repo.exists?(Search.PgArticles.matching(base, text))}
    end
  end
end
