defmodule GroupherServer.CMS.Interactions.MemberPreviews.Cache do
  @moduledoc """
  Registers both preview transitions against each affected binding's public cache tags.

      pending or published batch -> public Article bindings -> cache invalidations
  """
  import Ecto.Query
  alias GroupherServer.{CMS, PublicCache, Repo}
  alias CMS.Articles.Pagination
  alias CMS.Model.{Article, Comment}

  @doc "Registers this phase once per binding admitted by the public Article or Doc scope."
  def invalidate(multi, key, phase) do
    {article_id, thread, event} = parent(key)

    thread
    |> Pagination.public_binding_ids()
    |> where(
      [article, gate_article_binding: binding],
      article.id == ^article_id and binding.inner_id > 0
    )
    |> exclude(:select)
    |> order_by([gate_article_binding: b], b.id)
    |> select(
      [gate_article_binding: b, gate_community: c],
      {b.id,
       %{
         id: b.article_id,
         thread: b.thread,
         community: c.slug,
         community_id: c.id,
         inner_id: b.inner_id
       }}
    )
    |> Repo.all()
    |> Enum.reduce(multi, fn {binding, aggregate}, acc ->
      PublicCache.invalidate(acc, event, aggregate,
        causation_id: causation_id(key.batch_id, phase, binding)
      )
    end)
  end

  @doc "Derives the UUIDv5 for one binding and phase under the immutable batch UUID."
  def causation_id(batch_id, phase, binding) do
    namespace = Ecto.UUID.dump!(batch_id)

    <<a::48, _::4, b::12, _::2, c::62, _::binary>> =
      :crypto.hash(:sha, [namespace, "#{phase}/#{binding}"])

    Ecto.UUID.load!(<<a::48, 5::4, b::12, 2::2, c::62>>)
  end

  defp parent(%{article_id: id}) when not is_nil(id) do
    thread = Repo.one!(from(a in Article, where: a.id == ^id, select: a.thread))
    {id, thread, :article_content_changed}
  end

  defp parent(%{comment_id: id}) do
    {article_id, thread} =
      Repo.one!(from(c in Comment, where: c.id == ^id, select: {c.article_id, c.thread}))

    {article_id, thread, :comments_content_changed}
  end
end
