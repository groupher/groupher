defmodule GroupherServer.CMS.Articles.Public do
  @moduledoc """
  Owns the atomic current Snapshot selection and its independent public body.

      locked Article + immutable Snapshot -> Public + PublicBody -> public readers

  Publish owns admission, Receipt and effects. Rebuild only repairs the currently
  selected version; neither path commits independently of its caller.
  """
  import Ecto.Query

  alias GroupherServer.{CMS, Repo}
  alias CMS.Articles.Body

  alias CMS.Model.{
    Article,
    ArticleBodyDocument,
    ArticleSnapshot,
    ArticlePublic,
    ArticlePublicBody
  }

  @head_fields ArticlePublic.__schema__(:fields)
  @body_fields ArticlePublicBody.__schema__(:fields)

  @doc "Selects a same-Article Snapshot and atomically copies its complete public projection."
  def select_snapshot(article, snapshot, actor, opts \\ [])

  def select_snapshot(
        %Article{id: article_id},
        %ArticleSnapshot{id: snapshot_id, article_id: article_id},
        actor,
        opts
      ) do
    in_transaction(fn ->
      with %Article{} <- lock_article(article_id),
           previous = lock_public(article_id),
           %ArticleSnapshot{} = snapshot <-
             Repo.get_by(ArticleSnapshot, id: snapshot_id, article_id: article_id) do
        write(
          previous,
          snapshot,
          actor.id,
          Keyword.get(opts, :published_at, DateTime.utc_now(:second))
        )
      else
        nil -> {:error, :snapshot_not_found}
      end
    end)
  end

  def select_snapshot(_, _, _, _), do: {:error, :snapshot_owner_mismatch}

  @doc "使用发布事务已锁定的文章、公开头和预载快照正文，批量写入公开投影。"
  def select_snapshots([], _, _), do: {:ok, []}

  def select_snapshots(resources, actor, %DateTime{utc_offset: 0, std_offset: 0} = now)
      when is_list(resources) and is_integer(actor.id) and actor.id > 0 do
    ids = Enum.map(resources, & &1.row.article.id)

    with true <- Repo.in_transaction?(),
         true <- length(ids) == length(Enum.uniq(ids)),
         {:ok, rows} <- projections(Enum.sort_by(resources, & &1.row.article.id), actor.id, now),
         {:ok, heads} <- batch_replace(ArticlePublic, @head_fields, Enum.map(rows, &elem(&1, 0))),
         {:ok, bodies} <-
           batch_replace(ArticlePublicBody, @body_fields, Enum.map(rows, &elem(&1, 1))) do
      {:ok, Enum.map(ids, fn id -> %{Map.fetch!(heads, id) | body: Map.fetch!(bodies, id)} end)}
    else
      false ->
        if Repo.in_transaction?() do
          {:error, :snapshot_owner_mismatch}
        else
          {:error, :transaction_required}
        end

      {:error, _} = error ->
        error
    end
  end

  def select_snapshots(_, _, _), do: {:error, :invalid_doc_public_selection}

  defp projections(resources, actor_id, now) do
    Enum.reduce_while(resources, {:ok, []}, fn resource, {:ok, rows} ->
      case projection(resource, actor_id, now) do
        {:ok, row} -> {:cont, {:ok, [row | rows]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, rows} -> {:ok, Enum.reverse(rows)}
      error -> error
    end
  end

  defp projection(
         %{
           row: %{article: %Article{thread: :doc, id: id}},
           snapshot: %ArticleSnapshot{article_id: id} = snapshot,
           candidate: %{body: document},
           previous: previous
         },
         actor_id,
         now
       ) do
    with {:ok, :pass} <- verify_snapshot_body(snapshot, document),
         true <- is_nil(previous) or match?(%ArticlePublic{article_id: ^id}, previous),
         {:ok, head} <-
           validated(
             @head_fields,
             ArticlePublic.changeset(
               %ArticlePublic{},
               head_attrs(snapshot, document, actor_id, now)
             ),
             now
           ),
         {:ok, body} <-
           validated(
             @body_fields,
             ArticlePublicBody.changeset(
               %ArticlePublicBody{},
               Map.merge(document, %{article_id: id, snapshot_id: snapshot.id})
             ),
             now
           ) do
      {:ok, {head, body}}
    else
      false -> {:error, :public_conflict}
      error -> error
    end
  end

  defp projection(_, _, _), do: {:error, :snapshot_owner_mismatch}

  defp verify_snapshot_body(
         %ArticleSnapshot{
           article_id: id,
           body_id: body_id,
           body:
             %CMS.Model.ArticleBody{
               id: body_id,
               article_id: id,
               type: :snapshot
             } = body
         },
         document
       )
       when is_binary(body_id) do
    if ArticleBodyDocument.document(body) == document do
      {:ok, :pass}
    else
      {:error, :snapshot_owner_mismatch}
    end
  end

  defp verify_snapshot_body(_, _), do: {:error, :snapshot_owner_mismatch}

  defp validated(fields, changeset, now) do
    with {:ok, value} <- Ecto.Changeset.apply_action(changeset, :insert) do
      {:ok, value |> Map.take(fields) |> Map.merge(%{inserted_at: now, updated_at: now})}
    end
  end

  defp batch_replace(model, fields, rows) do
    fields = fields -- [:article_id, :inserted_at]

    case Repo.insert_all(model, rows,
           conflict_target: [:article_id],
           on_conflict: {:replace, fields},
           returning: true
         ) do
      {count, saved} when count == length(rows) -> {:ok, Map.new(saved, &{&1.article_id, &1})}
      _ -> {:error, :public_conflict}
    end
  end

  @doc "Rebuilds only the requested current Snapshot under the publication locks, preserving publication facts."
  def rebuild(%Article{id: article_id}, snapshot_id) do
    in_transaction(fn ->
      with %Article{} <- lock_article(article_id),
           %ArticlePublic{snapshot_id: ^snapshot_id} = public <- lock_public(article_id),
           %ArticleSnapshot{} = snapshot <-
             Repo.get_by(ArticleSnapshot, id: snapshot_id, article_id: article_id) do
        write(public, snapshot, public.published_by_id, public.published_at)
      else
        %ArticlePublic{} -> {:error, :public_conflict}
        nil -> {:error, :public_not_found}
      end
    end)
  end

  @doc "Reads the public head, matching body and immutable metadata in one SQL snapshot."
  def current(article_id) do
    query =
      from(p in ArticlePublic,
        join: b in ArticlePublicBody,
        on: b.article_id == p.article_id and b.snapshot_id == p.snapshot_id,
        join: s in ArticleSnapshot,
        on: s.article_id == p.article_id and s.id == p.snapshot_id,
        where: p.article_id == ^article_id,
        select: {%{p | body: b}, s}
      )

    case Repo.one(query) do
      nil -> {:error, :public_not_found}
      pair -> {:ok, pair}
    end
  end

  @doc "Reads the exact selected public body; missing projections never fall back to history."
  def body(%ArticlePublic{
        article_id: article_id,
        snapshot_id: snapshot_id,
        body: %ArticlePublicBody{article_id: article_id, snapshot_id: snapshot_id} = body
      }) do
    {:ok, ArticleBodyDocument.document(body)}
  end

  def body(%ArticlePublic{article_id: article_id, snapshot_id: snapshot_id}) do
    case Repo.get_by(ArticlePublicBody, article_id: article_id, snapshot_id: snapshot_id) do
      nil -> {:error, :public_body_missing}
      body -> {:ok, ArticleBodyDocument.document(body)}
    end
  end

  @doc "Loads the current public selection for a stable Article."
  @spec get(Article.t()) :: {:ok, ArticlePublic.t()} | {:error, :not_found}
  def get(%Article{id: article_id}) do
    case Repo.get(ArticlePublic, article_id) do
      %ArticlePublic{} = public -> {:ok, public}
      nil -> {:error, :not_found}
    end
  end

  defp write(previous, snapshot, actor_id, published_at) do
    document = Body.document(snapshot)

    attrs = head_attrs(snapshot, document, actor_id, published_at)

    with {:ok, public} <-
           (previous || %ArticlePublic{})
           |> ArticlePublic.changeset(attrs)
           |> Repo.insert_or_update(),
         body = Repo.get(ArticlePublicBody, snapshot.article_id) || %ArticlePublicBody{},
         {:ok, body} <-
           body
           |> ArticlePublicBody.changeset(
             Map.merge(document, %{article_id: snapshot.article_id, snapshot_id: snapshot.id})
           )
           |> Repo.insert_or_update() do
      {:ok, %{public | body: body}}
    end
  end

  defp head_attrs(snapshot, document, actor_id, published_at) do
    %{
      article_id: snapshot.article_id,
      snapshot_id: snapshot.id,
      published_at: published_at,
      published_by_id: actor_id,
      title: snapshot.title,
      digest: snapshot.digest,
      slug: snapshot.slug,
      plain_text: document.plain_text,
      thumbnail: document.thumbnail
    }
  end

  defp lock_article(id), do: Repo.one(from(a in Article, where: a.id == ^id, lock: "FOR UPDATE"))

  defp lock_public(id) do
    Repo.one(from(p in ArticlePublic, where: p.article_id == ^id, lock: "FOR UPDATE"))
  end

  defp in_transaction(fun) do
    if Repo.in_transaction?(), do: Repo.transact(fun), else: {:error, :transaction_required}
  end
end
