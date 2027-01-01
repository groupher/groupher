defmodule GroupherServer.CMS.DocTree.Publish.AlignDefault do
  @moduledoc """
  Aligns a Doc default WorkingCopy to its selected Queue publication.

      admitted Release -> locked source, Q, Public and D -> merged D or conflict facts

  A conflict is recorded before the Release removes the member. The caller
  must roll back every error; this step owns neither admission nor a transaction.
  """

  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Repo}
  alias Accounts.Model.User
  alias CMS.Articles.WorkingCopy.Store
  alias CMS.DocTree.Publish.{ContentMerge, ReleaseResources}
  alias CMS.Model.{ArticlePublic, Community, DocsPostPublishConflict, DocsQueueArticle}

  @fields ~w(title digest slug subtitle link_addr template_key cover_url cover_url_dark cover_edit)a

  @doc "按已选公开头的顺序对齐 D，任一失败由发布事务整体回滚。"
  def batch_align(community, pairs, actor) when is_list(pairs) do
    retained = retained_ids(pairs)

    Enum.reduce_while(pairs, {:ok, []}, fn {resource, public}, {:ok, results} ->
      retained? = MapSet.member?(retained, resource.row.article.id)

      case align(community, resource, public, actor, retained?) do
        {:ok, result} -> {:cont, {:ok, [result | results]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, results} -> {:ok, Enum.reverse(results)}
      error -> error
    end
  end

  @doc "复用本次选版和锁定的来源与默认副本，合并未发布编辑或登记冲突。"
  def align(community, %ReleaseResources{} = resource, public, actor) do
    case batch_align(community, [{resource, public}], actor) do
      {:ok, [result]} -> {:ok, result}
      {:error, _} = error -> error
    end
  end

  def align(_, _, _, _), do: {:error, :invalid_docs_collection}

  # 发布后仍被其他队列引用的 D 会留在编辑器中，必须先对齐新公开头。
  defp retained_ids([]), do: MapSet.new()

  defp retained_ids([{first, _} | _] = pairs) do
    queue_id = first.row.member.queue_id
    ids = Enum.map(pairs, fn {resource, _} -> resource.row.article.id end)

    Repo.all(
      from(m in DocsQueueArticle,
        where: m.article_id in ^ids and m.queue_id != ^queue_id,
        select: m.article_id
      )
    )
    |> MapSet.new()
  end

  defp align(
         %Community{docs_collection_id: collection_id} = community,
         %ReleaseResources{row: row, document: document, snapshot: released, candidate: source},
         %ArticlePublic{} = public,
         %User{} = actor,
         retained?
       )
       when is_binary(collection_id) do
    base = document.source
    target = document.default

    with true <- public.article_id == row.article.id and public.snapshot_id == released.id,
         {:ok, default_changes} <- ContentMerge.exclusive_changes(base, target, base) do
      mode = if default_changes == [], do: :fast_forward, else: :merge
      align_content(community, row, released, base, source, target, actor, mode, retained?)
    else
      false -> {:error, :public_conflict}
      {:error, _} = error -> error
    end
  end

  defp align(_, _, _, _, _), do: {:error, :invalid_docs_collection}

  defp align_content(community, locked, released, base, source, target, actor, mode, retained?) do
    case ContentMerge.merge(base, source, target, mode: mode) do
      {:error, {:merge_conflict, fields}} ->
        attrs = %{
          community_id: community.id,
          collection_id: community.docs_collection_id,
          article_id: locked.article.id,
          base_snapshot_id: locked.source.id,
          published_snapshot_id: released.id,
          default_revision: locked.default.revision
        }

        with {:ok, conflict} <-
               %DocsPostPublishConflict{}
               |> DocsPostPublishConflict.changeset(attrs)
               |> Repo.insert() do
          {:ok,
           %{
             status: :conflict,
             fields: fields,
             conflict: conflict,
             default_revision: locked.default.revision,
             base_snapshot_id: locked.source.id,
             published_snapshot_id: released.id
           }}
        end

      {:ok, selected} ->
        with {:ok, unpublished} <- ContentMerge.exclusive_changes(source, selected.fields, source),
             {:ok, changed} <- ContentMerge.exclusive_changes(target, selected.fields, target) do
          cond do
            unpublished == [] and (not retained? or changed == []) ->
              {:ok, %{status: :clean, working_copy: locked.default}}

            changed == [] ->
              {:ok, %{status: :unchanged, working_copy: locked.default}}

            true ->
              save(community, locked.default, released, selected, actor, mode)
          end
        end

      {:error, _reason} = error ->
        error
    end
  end

  defp save(community, default, released, selected, actor, mode) do
    attrs =
      selected.fields
      |> Map.take(@fields)
      |> Map.put(:tag_ids, selected.fields.tags)
      |> Map.put(:asset_refs, selected.fields.asset_refs)

    body_source = if selected.origins.body == :source, do: released, else: default

    with {:ok, saved} <-
           Store.save_merged_loaded(
             default,
             body_source,
             attrs,
             selected.fields.cover_refs,
             actor,
             default.revision,
             community.id
           ) do
      {:ok, %{status: mode, working_copy: saved}}
    end
  end
end
