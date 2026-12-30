defmodule GroupherServer.CMS.DocTree.Publish.ContentState do
  @moduledoc """
  Loads the complete Doc content owned by a WorkingCopy or Snapshot.

      transaction-owned content row -> typed fields, cover, tags and asset refs -> merge input

  Callers own authorization and must read under the appropriate content locks
  or a consistent read-only transaction. Missing dependent content is an error.
  """

  import Ecto.Query

  alias GroupherServer.{CMS, Repo}

  alias CMS.Articles.WorkingCopy.Query

  alias CMS.Model.{
    Article,
    ArticleAssetRef,
    ArticleSnapshot,
    ArticleWorkingCopy,
    CoverEditSnapshot,
    CoverEditWorkingCopy
  }

  @cover_fields ~w(format_version canvas_width canvas_height light dark)a
  @asset_fields ~w(asset_id usage position block_id block_type alt title source meta)a

  @doc "Loads one already authorized Doc content owner with its complete dependent fields."
  def load(owner) do
    with {:ok, [state]} <- load_batch([owner]), do: {:ok, state}
  end

  @doc "Loads authorized owners under the same locks as load/1, preserving order and duplicates."
  def load_batch([]), do: {:ok, []}

  def load_batch(owners) when is_list(owners) do
    groups = Enum.group_by(owners, &owner_type/1)
    works = Map.get(groups, :working_copy, [])
    snapshots = Map.get(groups, :snapshot, [])
    article_ids = Enum.map(works ++ snapshots, & &1.article_id)

    threads =
      from(article in Article,
        where: article.id in ^article_ids,
        select: {article.id, article.thread}
      )
      |> Repo.all()
      |> Map.new()

    with {:ok, work_data} <-
           preload(:working_copy, works, CoverEditWorkingCopy, :working_copy_id),
         {:ok, snapshot_data} <-
           preload(:snapshot, snapshots, CoverEditSnapshot, :snapshot_id) do
      data = %{working_copy: work_data, snapshot: snapshot_data}

      owners
      |> Enum.reduce_while({:ok, []}, fn owner, {:ok, states} ->
        case state(owner, threads, data) do
          {:ok, state} -> {:cont, {:ok, [state | states]}}
          {:error, _} = error -> {:halt, error}
        end
      end)
      |> case do
        {:ok, states} -> {:ok, build_states(Enum.reverse(states))}
        error -> error
      end
    end
  end

  def load_batch(_), do: {:error, :invalid_doc_content_owner}

  defp owner_type(%ArticleWorkingCopy{}), do: :working_copy
  defp owner_type(%ArticleSnapshot{}), do: :snapshot
  defp owner_type(_), do: :invalid

  defp cover_id(%ArticleWorkingCopy{} = work), do: work.cover_edit_working_copy_id
  defp cover_id(%ArticleSnapshot{} = snapshot), do: snapshot.cover_edit_snapshot_id

  defp preload(_type, [], _cover_model, _owner_field), do: {:ok, nil}

  defp preload(type, owners, cover_model, owner_field) do
    ids = Enum.map(owners, & &1.id)
    cover_ids = owners |> Enum.map(&cover_id/1) |> Enum.reject(&is_nil/1)

    with {:ok, data} <- Query.doc_fields_batch(type, ids) do
      refs =
        from(ref in ArticleAssetRef,
          where:
            field(ref, ^owner_field) in ^ids and
              ref.usage in [:attachment, :cover, :cover_dark],
          select: {field(ref, ^owner_field), map(ref, ^@asset_fields)}
        )
        |> Repo.all()
        |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

      {:ok, Map.merge(data, %{covers: covers(cover_model, cover_ids), refs: refs})}
    end
  end

  defp covers(_model, []), do: %{}

  defp covers(model, ids) do
    from(cover in model, where: cover.id in ^ids, select: {cover.id, map(cover, ^@cover_fields)})
    |> Repo.all()
    |> Map.new()
  end

  defp state(%type{} = owner, threads, data) when type in [ArticleWorkingCopy, ArticleSnapshot] do
    index = Map.fetch!(data, owner_type(owner))

    with {:ok, :pass} <- doc_owner(threads[owner.article_id]),
         {:ok, fields} <-
           fetch(index.fields, {owner.id, owner.article_id}, :thread_fields_not_found),
         {:ok, cover} <- fetch_cover(index.covers, cover_id(owner)) do
      tags = Map.get(index.tags, owner.id, [])
      refs = Map.get(index.refs, owner.id, [])
      {:ok, {owner, fields, tags, cover, refs}}
    end
  end

  defp state(_, _, _), do: {:error, :invalid_doc_content_owner}

  defp doc_owner(:doc), do: {:ok, :pass}
  defp doc_owner(nil), do: {:error, :article_not_found}
  defp doc_owner(_), do: {:error, :not_a_doc}

  defp fetch_cover(_covers, nil), do: {:ok, nil}
  defp fetch_cover(covers, id), do: fetch(covers, id, :cover_edit_not_found)

  defp fetch(index, key, error) do
    case Map.fetch(index, key) do
      {:ok, value} -> {:ok, value}
      :error -> {:error, error}
    end
  end

  defp build_states(states) do
    owners = Enum.map(states, &elem(&1, 0))
    groups = Enum.group_by(owners, &owner_type/1)

    bodies =
      for {type, rows} <- groups, owner <- Repo.preload(rows, :body), into: %{} do
        {{type, owner.id}, owner.body}
      end

    Enum.map(states, fn {owner, typed, tags, cover, refs} ->
      body = Map.fetch!(bodies, {owner_type(owner), owner.id})
      build(%{owner | body: body}, typed, tags, cover, refs)
    end)
  end

  defp build(owner, typed, tags, cover, refs) do
    owner
    |> Map.take([:title, :digest, :slug])
    |> Map.merge(typed)
    |> Map.put(:body, CMS.Articles.Body.document(owner))
    |> Map.put(:tags, tags)
    |> Map.put(:cover_edit, cover)
    |> Map.put(
      :asset_refs,
      Enum.filter(refs, &(&1.usage == :attachment and &1.source != "plate"))
    )
    |> Map.put(:cover_refs, Enum.filter(refs, &(&1.usage in [:cover, :cover_dark])))
  end
end
