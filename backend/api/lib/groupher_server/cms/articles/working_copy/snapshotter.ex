defmodule GroupherServer.CMS.Articles.WorkingCopy.Snapshotter do
  @moduledoc """
  Freezes saved content into an immutable Snapshot or clones a Snapshot into a new owner.

      authorized transaction -> WorkingCopy revision -> Snapshot
      immutable Snapshot -> independent WorkingCopy + owner references
  """

  import Ecto.Query

  alias GroupherServer.{CMS, Repo, Accounts}
  alias Accounts.Model.User
  alias CMS.Articles.{Body, Publishable}
  alias CMS.Assets.Refs, as: AssetRefs

  alias CMS.Model.{
    Article,
    ArticleBody,
    ArticleSnapshot,
    ArticleSnapshotBlog,
    ArticleSnapshotChangelog,
    ArticleSnapshotDoc,
    ArticleSnapshotPost,
    ArticleSnapshotTag,
    ArticleWorkingCopy,
    ArticleWorkingCopyBlog,
    ArticleWorkingCopyChangelog,
    ArticleWorkingCopyDoc,
    ArticleWorkingCopyPost,
    ArticleWorkingCopyTag,
    CoverEditSnapshot,
    CoverEditWorkingCopy,
    PageAnnotation
  }

  @snapshot_fields ~w(title digest slug)a

  @doc "Freezes the expected saved revision; callers must already have authorized the command."
  def freeze_in_transaction(working_copy_id, revision, actor, command_id)
      when is_binary(working_copy_id) and is_integer(revision) and is_binary(command_id) and
             (is_struct(actor, User) or actor == :system) do
    with {:ok, :pass} <- require_transaction(),
         {:ok, work} <- lock_work(working_copy_id),
         {:ok, :pass} <- ensure_revision(work, revision) do
      article = Repo.get!(Article, work.article_id)
      freeze_locked(article, work, actor, command_id)
    end
  end

  @doc false
  def freeze_locked(
        %Article{} = article,
        %ArticleWorkingCopy{} = work,
        actor,
        command_id
      )
      when is_struct(actor, User) or actor == :system do
    with {:ok, existing} <- existing_snapshot(work) do
      case existing do
        %ArticleSnapshot{} = snapshot -> {:ok, snapshot}
        nil -> freeze_new_snapshot(article, work, actor, command_id)
      end
    end
  end

  @doc "按已锁定队列行和同序内容冻结 Docs，复用同一副本修订的快照。调用方负责整批回滚。"
  def batch_freeze_locked(rows, documents, actor, command_id)
      when is_list(rows) and is_list(documents) and is_binary(command_id) and
             (is_struct(actor, User) or actor == :system) do
    with {:ok, :pass} <- require_transaction(),
         {:ok, inputs} <- validate_inputs(rows, documents),
         {:ok, snapshots} <- freeze_docs(inputs, actor, command_id) do
      {:ok, Enum.map(rows, &Map.fetch!(snapshots, &1.copy.id))}
    end
  end

  def batch_freeze_locked(_, _, _, _), do: {:error, :invalid_queue_member_owner}

  @doc "由入队事务传入按文章排序、已锁且预载正文的默认副本，按同序冻结并创建独立队列副本。"
  def fork_docs_batch_in_transaction(locked, queue_id, %User{} = actor, command_id)
      when is_list(locked) and is_binary(queue_id) and is_binary(command_id) do
    with {:ok, :pass} <- require_transaction(),
         {:ok, inputs} <- default_inputs(locked),
         {:ok, snapshots} <- freeze_docs(inputs, actor, command_id),
         ordered = Enum.map(locked, fn {_, work} -> Map.fetch!(snapshots, work.id) end),
         {:ok, sources} <- lock_fork_sources(ordered, queue_id),
         {:ok, copies} <- insert_forks(sources, queue_id, actor) do
      {:ok, Enum.zip(ordered, copies)}
    end
  end

  def fork_docs_batch_in_transaction(_, _, _, _), do: {:error, :invalid_queue_member_owner}

  defp default_inputs(locked) do
    Enum.reduce_while(locked, {:ok, %{}}, fn row, {:ok, acc} ->
      with {%Article{thread: :doc, id: id},
            %ArticleWorkingCopy{
              scope_type: :default,
              article_id: id,
              scope_id: id,
              body: %ArticleBody{article_id: id, type: :working_copy} = body
            } = work} <- row,
           true <- work.body_id == body.id and not Map.has_key?(acc, work.id),
           {:ok, :pass} <- Publishable.validate(work) do
        {:cont, {:ok, Map.put(acc, work.id, {work, %{body: Body.document(work)}})}}
      else
        {:error, _} = error -> {:halt, error}
        _ -> {:halt, {:error, :invalid_queue_member_owner}}
      end
    end)
  end

  defp lock_fork_sources([], _), do: {:ok, []}

  defp lock_fork_sources(ordered, queue_id) do
    ids = Enum.map(ordered, & &1.article_id)
    snapshot_ids = Enum.map(ordered, & &1.id)

    articles =
      Repo.all(from(a in Article, where: a.id in ^ids, order_by: a.id, lock: "FOR UPDATE"))

    snapshots =
      Repo.all(
        from(s in ArticleSnapshot,
          where: s.id in ^snapshot_ids,
          order_by: s.id,
          lock: "FOR UPDATE"
        )
      )

    cond do
      length(articles) != length(ids) ->
        {:error, :article_not_found}

      length(snapshots) != length(ids) ->
        {:error, :snapshot_not_found}

      Enum.any?(articles, &(&1.thread != :doc)) ->
        {:error, :snapshot_owner_mismatch}

      Repo.exists?(
        from(w in ArticleWorkingCopy,
          where: w.article_id in ^ids and w.scope_type == :workspace and w.scope_id == ^queue_id
        )
      ) ->
        {:error, :scope_occupied}

      true ->
        by_id = snapshots |> Repo.preload(:body) |> Map.new(&{&1.id, &1})
        docs = Repo.all(from(d in ArticleSnapshotDoc, where: d.snapshot_id in ^snapshot_ids))
        docs = Map.new(docs, &{&1.snapshot_id, &1})

        Enum.reduce_while(ordered, {:ok, []}, fn expected, {:ok, acc} ->
          snapshot = Map.fetch!(by_id, expected.id)

          cond do
            snapshot.article_id != expected.article_id or
              snapshot.source_working_copy_id != expected.source_working_copy_id or
                snapshot.source_revision != expected.source_revision ->
              {:halt, {:error, :snapshot_owner_mismatch}}

            not Map.has_key?(docs, snapshot.id) ->
              {:halt, {:error, :snapshot_thread_fields_not_found}}

            true ->
              {:cont, {:ok, [{snapshot, Map.fetch!(docs, snapshot.id)} | acc]}}
          end
        end)
        |> case do
          {:ok, rows} -> {:ok, Enum.reverse(rows)}
          error -> error
        end
    end
  end

  defp insert_forks(sources, queue_id, actor) do
    now = DateTime.utc_now(:second)

    sources
    |> Enum.chunk_every(25)
    |> Enum.reduce_while({:ok, []}, fn chunk, {:ok, acc} ->
      with {:ok, prepared} <- prepare_forks(chunk, queue_id, actor, now),
           {:ok, copies} <- insert_fork_chunk(prepared),
           {:ok, :pass} <- clone_memberships(chunk, copies) do
        {:cont, {:ok, acc ++ copies}}
      else
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp prepare_forks(chunk, queue_id, actor, now) do
    {_, _, fields} = typed_extension(:doc)

    Enum.reduce_while(chunk, {:ok, []}, fn {snapshot, doc}, {:ok, acc} ->
      with {:ok, cover} <- clone_cover(snapshot.cover_edit_snapshot_id),
           attrs =
             clone_attrs(snapshot, %{scope_type: :workspace, scope_id: queue_id}, cover, actor),
           {:ok, copy} <-
             %ArticleWorkingCopy{}
             |> ArticleWorkingCopy.changeset(attrs)
             |> Ecto.Changeset.apply_action(:insert),
           id = Ecto.UUID.generate(),
           typed = Map.put(Map.take(doc, fields), :working_copy_id, id),
           {:ok, extension} <-
             %ArticleWorkingCopyDoc{}
             |> ArticleWorkingCopyDoc.changeset(typed)
             |> Ecto.Changeset.apply_action(:insert) do
        body = %{copy.body | id: Ecto.UUID.generate(), inserted_at: now, updated_at: now}
        copy = %{copy | id: id, body_id: body.id, inserted_at: now, updated_at: now}
        extension = %{extension | inserted_at: now, updated_at: now}
        {:cont, {:ok, [{body, copy, extension} | acc]}}
      else
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, rows} -> {:ok, Enum.reverse(rows)}
      error -> error
    end
  end

  defp insert_fork_chunk(prepared) do
    bodies = Enum.map(prepared, &columns(elem(&1, 0), ArticleBody.__schema__(:fields)))
    copies = Enum.map(prepared, &columns(elem(&1, 1), ArticleWorkingCopy.__schema__(:fields)))

    extensions =
      Enum.map(prepared, &columns(elem(&1, 2), ArticleWorkingCopyDoc.__schema__(:fields)))

    count = length(prepared)

    with {^count, _} <- Repo.insert_all(ArticleBody, bodies),
         {^count, inserted} <- Repo.insert_all(ArticleWorkingCopy, copies, returning: true),
         {^count, _} <- Repo.insert_all(ArticleWorkingCopyDoc, extensions) do
      by_id = Map.new(inserted, &{&1.id, &1})
      {:ok, Enum.map(copies, &Map.fetch!(by_id, &1.id))}
    else
      _ -> {:error, :snapshot_owner_mismatch}
    end
  end

  defp clone_memberships(chunk, copies) do
    targets =
      Map.new(Enum.zip(chunk, copies), fn {{snapshot, _}, copy} -> {snapshot.id, copy.id} end)

    ids = Map.keys(targets)
    copy_ids = Map.values(targets)
    tags = Repo.all(from(t in ArticleSnapshotTag, where: t.snapshot_id in ^ids))

    rows =
      Enum.map(tags, &%{working_copy_id: Map.fetch!(targets, &1.snapshot_id), tag_id: &1.tag_id})

    Repo.insert_all(ArticleWorkingCopyTag, rows)

    with {:ok, _} <- AssetRefs.copy_snapshot_refs_to_working_copies(targets) do
      Repo.delete_all(from(a in PageAnnotation, where: a.working_copy_id in ^copy_ids))

      annotations =
        from(a in PageAnnotation,
          join: s in ArticleSnapshot,
          on: s.id == a.snapshot_id,
          join: w in ArticleWorkingCopy,
          on: w.article_id == s.article_id,
          where: s.id in ^ids and w.id in ^copy_ids,
          select: %{
            working_copy_id: w.id,
            image_asset_id: a.image_asset_id,
            thumbnail_asset_id: a.thumbnail_asset_id,
            item_key: a.item_key,
            position: a.position,
            note: a.note,
            anchor: a.anchor,
            visibility: a.visibility,
            inserted_at: a.inserted_at,
            updated_at: a.updated_at
          }
        )

      Repo.insert_all(PageAnnotation, annotations)
      {:ok, :pass}
    end
  end

  defp validate_inputs(rows, documents) do
    ids = for %{article: %Article{id: id}} <- rows, do: id

    if length(rows) == length(documents) and length(Enum.uniq(ids)) == length(rows) do
      Enum.reduce_while(Enum.zip(rows, documents), {:ok, %{}}, fn {row, document}, {:ok, acc} ->
        with %{article: %Article{thread: :doc, id: id}, copy: %ArticleWorkingCopy{} = work} <- row,
             false <- Map.has_key?(acc, work.id),
             true <- work.article_id == id and work.scope_type == :workspace,
             %{article_id: ^id, queue: %{body: %{json: json}} = content} <- document,
             true <- Map.take(content, @snapshot_fields) == Map.take(work, @snapshot_fields),
             {:ok, :pass} <- Publishable.validate(%{title: work.title, body_json: json}) do
          {:cont, {:ok, Map.put(acc, work.id, {work, content})}}
        else
          {:error, _} = error -> {:halt, error}
          true -> {:halt, {:error, :invalid_queue_member_owner}}
          _ -> {:halt, {:error, :snapshot_owner_mismatch}}
        end
      end)
    else
      {:error, :invalid_queue_member_owner}
    end
  end

  defp freeze_docs(inputs, _, _) when map_size(inputs) == 0, do: {:ok, %{}}

  defp freeze_docs(inputs, actor, command_id) do
    ids = Map.keys(inputs)

    sources =
      Repo.all(
        from(w in ArticleWorkingCopy,
          left_join: doc in ArticleWorkingCopyDoc,
          on: doc.working_copy_id == w.id,
          left_join: snapshot in ArticleSnapshot,
          on: snapshot.source_working_copy_id == w.id and snapshot.source_revision == w.revision,
          where: w.id in ^ids,
          order_by: w.article_id,
          select: {w, doc, snapshot}
        )
      )

    with true <- length(sources) == map_size(inputs),
         {:ok, existing, pending} <- partition_sources(sources, inputs),
         {:ok, fresh} <- insert_docs(pending, actor, command_id) do
      {:ok, Map.merge(existing, fresh)}
    else
      false -> {:error, :snapshot_owner_mismatch}
      {:error, _} = error -> error
    end
  end

  defp partition_sources(sources, inputs) do
    Enum.reduce_while(sources, {:ok, %{}, []}, fn {current, doc, snapshot},
                                                  {:ok, found, pending} ->
      {work, content} = Map.fetch!(inputs, current.id)

      cond do
        current.article_id != work.article_id or current.body_id != work.body_id ->
          {:halt, {:error, :snapshot_owner_mismatch}}

        current.revision != work.revision ->
          {:halt, {:error, :revision_conflict}}

        snapshot && snapshot.article_id != work.article_id ->
          {:halt, {:error, :snapshot_owner_mismatch}}

        snapshot ->
          {:cont, {:ok, Map.put(found, work.id, snapshot), pending}}

        is_nil(doc) ->
          {:halt, {:error, :working_copy_thread_fields_not_found}}

        true ->
          {:cont, {:ok, found, [{work, content.body, doc} | pending]}}
      end
    end)
  end

  defp insert_docs([], _, _), do: {:ok, %{}}

  defp insert_docs(pending, actor, command_id) do
    now = DateTime.utc_now(:second)

    pending
    |> Enum.reverse()
    |> Enum.chunk_every(25)
    |> Enum.reduce_while({:ok, %{}}, fn chunk, {:ok, acc} ->
      with {:ok, prepared} <- prepare_docs(chunk, actor, command_id, now),
           {:ok, snapshots} <- insert_chunk(prepared),
           {:ok, :pass} <- copy_memberships(snapshots) do
        {:cont, {:ok, Map.merge(acc, Map.new(snapshots, &{&1.source_working_copy_id, &1}))}}
      else
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp prepare_docs(chunk, actor, command_id, now) do
    {_, _, fields} = typed_extension(:doc)

    Enum.reduce_while(chunk, {:ok, []}, fn {work, body, doc}, {:ok, acc} ->
      with {:ok, cover} <- freeze_cover(work.cover_edit_working_copy_id, now),
           attrs = snapshot_attrs(work, work.article_id, body, cover, actor, command_id, now),
           {:ok, snapshot} <-
             %ArticleSnapshot{}
             |> ArticleSnapshot.changeset(attrs)
             |> Ecto.Changeset.apply_action(:insert),
           id = Ecto.UUID.generate(),
           typed = Map.put(Map.take(doc, fields), :snapshot_id, id),
           {:ok, extension} <-
             %ArticleSnapshotDoc{}
             |> ArticleSnapshotDoc.changeset(typed)
             |> Ecto.Changeset.apply_action(:insert) do
        body = %{snapshot.body | id: Ecto.UUID.generate(), inserted_at: now, updated_at: now}
        snapshot = %{snapshot | id: id, body_id: body.id, inserted_at: now}
        {:cont, {:ok, [{body, snapshot, %{extension | inserted_at: now}} | acc]}}
      else
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp insert_chunk(prepared) do
    bodies = Enum.map(prepared, &columns(elem(&1, 0), ArticleBody.__schema__(:fields)))
    snapshots = Enum.map(prepared, &columns(elem(&1, 1), ArticleSnapshot.__schema__(:fields)))
    extensions = Enum.map(prepared, &columns(elem(&1, 2), ArticleSnapshotDoc.__schema__(:fields)))
    count = length(prepared)

    with {^count, _} <- Repo.insert_all(ArticleBody, bodies),
         {^count, inserted} <- Repo.insert_all(ArticleSnapshot, snapshots, returning: true),
         {^count, _} <- Repo.insert_all(ArticleSnapshotDoc, extensions) do
      {:ok, inserted}
    else
      _ -> {:error, :snapshot_owner_mismatch}
    end
  end

  defp columns(row, fields), do: Map.take(row, fields)

  defp copy_memberships(snapshots) do
    ids = Enum.map(snapshots, & &1.id)

    tags =
      from(tag in ArticleWorkingCopyTag,
        join: s in ArticleSnapshot,
        on: s.source_working_copy_id == tag.working_copy_id,
        where: s.id in ^ids,
        select: %{snapshot_id: s.id, tag_id: tag.tag_id}
      )

    Repo.insert_all(ArticleSnapshotTag, tags)

    with {:ok, _} <- AssetRefs.copy_working_copy_refs_to_snapshots(ids) do
      annotations =
        from(a in PageAnnotation,
          join: s in ArticleSnapshot,
          on: s.source_working_copy_id == a.working_copy_id,
          where: s.id in ^ids,
          select: %{
            snapshot_id: s.id,
            image_asset_id: a.image_asset_id,
            thumbnail_asset_id: a.thumbnail_asset_id,
            item_key: a.item_key,
            position: a.position,
            note: a.note,
            anchor: a.anchor,
            visibility: a.visibility,
            inserted_at: a.inserted_at,
            updated_at: a.updated_at
          }
        )

      Repo.insert_all(PageAnnotation, annotations)
      {:ok, :pass}
    end
  end

  defp snapshot_attrs(work, article_id, document, cover, actor, command_id, captured_at) do
    work
    |> Map.take(@snapshot_fields)
    |> Map.merge(%{
      body: Map.merge(document, %{article_id: article_id, type: :snapshot}),
      article_id: article_id,
      source_working_copy_id: work.id,
      source_revision: work.revision,
      cover_edit_snapshot_id: cover,
      captured_by_id: captured_by_id(actor),
      capture_actor_type: capture_actor_type(actor),
      captured_at: captured_at,
      causation_command_id: command_id
    })
  end

  defp freeze_new_snapshot(article, work, actor, command_id) do
    captured_at = DateTime.utc_now() |> DateTime.truncate(:microsecond)
    work = Repo.preload(work, :body, force: true)
    document = Body.document(work)

    with {:ok, cover_snapshot_id} <- freeze_cover(work.cover_edit_working_copy_id, captured_at),
         params =
           snapshot_attrs(
             work,
             article.id,
             document,
             cover_snapshot_id,
             actor,
             command_id,
             captured_at
           ),
         {:ok, snapshot} <-
           %ArticleSnapshot{} |> ArticleSnapshot.changeset(params) |> Repo.insert(),
         {:ok, :pass} <- freeze_typed_fields(article.thread, work, snapshot),
         {:ok, :pass} <- freeze_tags(work, snapshot),
         {:ok, _asset_refs} <- AssetRefs.copy_working_copy_refs_to_snapshot(work.id, snapshot.id),
         {:ok, _} <-
           GroupherServer.CMS.Widgets.Annotations.copy(
             :working_copy_id,
             work.id,
             :snapshot_id,
             snapshot.id
           ) do
      {:ok, snapshot}
    end
  end

  defp captured_by_id(%User{id: id}), do: id
  defp captured_by_id(:system), do: nil
  defp capture_actor_type(%User{}), do: :user
  defp capture_actor_type(:system), do: :system

  @doc "Creates a new independent WorkingCopy from a Snapshot; caller owns Gate and Receipt."
  def fork_snapshot_in_transaction(snapshot_id, target_scope, %User{} = actor)
      when is_binary(snapshot_id) and is_map(target_scope) do
    with {:ok, :pass} <- require_transaction(),
         %ArticleSnapshot{} = identity <- Repo.get(ArticleSnapshot, snapshot_id),
         {:ok, article} <- lock_article(identity.article_id),
         {:ok, snapshot} <- lock_snapshot(snapshot_id),
         true <- snapshot.article_id == article.id,
         {:ok, :pass} <- validate_target_article(snapshot, target_scope),
         {:ok, :pass} <- ensure_scope_available(snapshot.article_id, target_scope),
         {:ok, cover_id} <- clone_cover(snapshot.cover_edit_snapshot_id),
         {:ok, work} <- clone_work(snapshot, target_scope, cover_id, actor),
         {:ok, :pass} <- clone_typed_fields(article.thread, snapshot, work),
         {:ok, :pass} <- clone_tags(snapshot, work),
         {:ok, _asset_refs} <- AssetRefs.copy_snapshot_refs_to_working_copy(snapshot.id, work.id),
         {:ok, _} <-
           GroupherServer.CMS.Widgets.Annotations.copy(
             :snapshot_id,
             snapshot.id,
             :working_copy_id,
             work.id
           ) do
      {:ok, work}
    else
      nil -> {:error, :snapshot_not_found}
      false -> {:error, :snapshot_owner_mismatch}
      {:error, _reason} = error -> error
    end
  end

  defp lock_work(id) do
    case Repo.one(from(work in ArticleWorkingCopy, where: work.id == ^id, lock: "FOR UPDATE")) do
      %ArticleWorkingCopy{} = work -> {:ok, work}
      nil -> {:error, :working_copy_not_found}
    end
  end

  defp lock_snapshot(id) do
    case Repo.one(
           from(snapshot in ArticleSnapshot, where: snapshot.id == ^id, lock: "FOR UPDATE")
         ) do
      %ArticleSnapshot{} = snapshot -> {:ok, snapshot}
      nil -> {:error, :snapshot_not_found}
    end
  end

  defp lock_article(id) do
    case Repo.one(from(article in Article, where: article.id == ^id, lock: "FOR UPDATE")) do
      %Article{} = article -> {:ok, article}
      nil -> {:error, :article_not_found}
    end
  end

  defp validate_target_article(snapshot, target_scope) do
    case Map.get(target_scope, :article_id, snapshot.article_id) do
      id when id == snapshot.article_id -> {:ok, :pass}
      _ -> {:error, :snapshot_owner_mismatch}
    end
  end

  defp ensure_scope_available(article_id, target_scope) do
    scope_type = Map.get(target_scope, :scope_type)
    scope_id = Map.get(target_scope, :scope_id)

    case Repo.get_by(ArticleWorkingCopy,
           article_id: article_id,
           scope_type: scope_type,
           scope_id: scope_id
         ) do
      nil -> {:ok, :pass}
      _work -> {:error, :scope_occupied}
    end
  end

  defp clone_cover(nil), do: {:ok, nil}

  defp clone_cover(id) do
    case Repo.get(CoverEditSnapshot, id) do
      %CoverEditSnapshot{} = cover ->
        attrs = Map.take(cover, ~w(format_version canvas_width canvas_height light dark)a)

        case %CoverEditWorkingCopy{}
             |> CoverEditWorkingCopy.changeset(attrs)
             |> Repo.insert() do
          {:ok, working_copy} -> {:ok, working_copy.id}
          {:error, _changeset} = error -> error
        end

      nil ->
        {:error, :cover_edit_snapshot_not_found}
    end
  end

  defp clone_attrs(snapshot, target_scope, cover_id, actor) do
    snapshot
    |> Map.take(@snapshot_fields)
    |> Map.merge(%{
      body:
        Map.merge(Body.document(snapshot), %{
          article_id: snapshot.article_id,
          type: :working_copy
        }),
      article_id: snapshot.article_id,
      scope_type: Map.get(target_scope, :scope_type),
      scope_id: Map.get(target_scope, :scope_id),
      revision: 1,
      cover_edit_working_copy_id: cover_id,
      created_by_id: actor.id,
      updated_by_id: actor.id
    })
  end

  defp clone_work(snapshot, target_scope, cover_id, actor) do
    attrs = clone_attrs(snapshot, target_scope, cover_id, actor)

    case %ArticleWorkingCopy{} |> ArticleWorkingCopy.changeset(attrs) |> Repo.insert() do
      {:ok, work} ->
        {:ok, work}

      {:error, changeset} ->
        if Enum.any?(changeset.errors, fn {_field, {_message, meta}} ->
             meta[:constraint] == :unique
           end) do
          {:error, :scope_occupied}
        else
          {:error, changeset}
        end
    end
  end

  defp existing_snapshot(work) do
    snapshot =
      Repo.one(
        from(snapshot in ArticleSnapshot,
          where:
            snapshot.source_working_copy_id == ^work.id and
              snapshot.source_revision == ^work.revision
        )
      )

    {:ok, snapshot}
  end

  defp freeze_cover(nil, _captured_at), do: {:ok, nil}

  defp freeze_cover(id, captured_at) do
    case Repo.get(CoverEditWorkingCopy, id) do
      %CoverEditWorkingCopy{} = cover ->
        params = %{
          format_version: cover.format_version,
          canvas_width: cover.canvas_width,
          canvas_height: cover.canvas_height,
          light: cover.light,
          dark: cover.dark,
          captured_at: captured_at
        }

        case %CoverEditSnapshot{} |> CoverEditSnapshot.changeset(params) |> Repo.insert() do
          {:ok, snapshot} -> {:ok, snapshot.id}
          {:error, _changeset} = error -> error
        end

      nil ->
        {:error, :cover_edit_not_found}
    end
  end

  defp freeze_typed_fields(:ticket, _work, _snapshot), do: {:ok, :pass}

  defp freeze_typed_fields(thread, work, snapshot) do
    {working_model, snapshot_model, fields} = typed_extension(thread)

    case Repo.get_by(working_model, working_copy_id: work.id) do
      nil ->
        {:error, :working_copy_thread_fields_not_found}

      row ->
        params = Map.take(row, fields) |> Map.put(:snapshot_id, snapshot.id)

        case snapshot_model |> struct() |> snapshot_model.changeset(params) |> Repo.insert() do
          {:ok, _row} -> {:ok, :pass}
          {:error, _changeset} = error -> error
        end
    end
  end

  defp typed_extension(:post) do
    {ArticleWorkingCopyPost, ArticleSnapshotPost,
     ~w(copy_right link_addr cover_url cover_url_dark)a}
  end

  defp typed_extension(:blog) do
    {ArticleWorkingCopyBlog, ArticleSnapshotBlog,
     ~w(copy_right link_addr cover_url cover_url_dark)a}
  end

  defp typed_extension(:changelog) do
    {ArticleWorkingCopyChangelog, ArticleSnapshotChangelog,
     ~w(copy_right link_addr cover_url cover_url_dark)a}
  end

  defp typed_extension(:doc) do
    {ArticleWorkingCopyDoc, ArticleSnapshotDoc,
     ~w(subtitle link_addr template_key cover_url cover_url_dark)a}
  end

  defp freeze_tags(work, snapshot) do
    tags = Repo.all(from(tag in ArticleWorkingCopyTag, where: tag.working_copy_id == ^work.id))

    Enum.reduce_while(tags, {:ok, :pass}, fn tag, {:ok, _} ->
      attrs = %{snapshot_id: snapshot.id, tag_id: tag.tag_id}

      case %ArticleSnapshotTag{} |> ArticleSnapshotTag.changeset(attrs) |> Repo.insert() do
        {:ok, _row} -> {:cont, {:ok, :pass}}
        {:error, _changeset} = error -> {:halt, error}
      end
    end)
  end

  defp clone_typed_fields(:ticket, _snapshot, _work), do: {:ok, :pass}

  defp clone_typed_fields(thread, snapshot, work) do
    {working_model, snapshot_model, fields} = typed_extension(thread)

    case Repo.get_by(snapshot_model, snapshot_id: snapshot.id) do
      nil ->
        {:error, :snapshot_thread_fields_not_found}

      row ->
        attrs = Map.take(row, fields) |> Map.put(:working_copy_id, work.id)

        case working_model |> struct() |> working_model.changeset(attrs) |> Repo.insert() do
          {:ok, _row} -> {:ok, :pass}
          {:error, _changeset} = error -> error
        end
    end
  end

  defp clone_tags(snapshot, work) do
    tags = Repo.all(from(tag in ArticleSnapshotTag, where: tag.snapshot_id == ^snapshot.id))

    Enum.reduce_while(tags, {:ok, :pass}, fn tag, {:ok, _} ->
      attrs = %{working_copy_id: work.id, tag_id: tag.tag_id}

      case %ArticleWorkingCopyTag{} |> ArticleWorkingCopyTag.changeset(attrs) |> Repo.insert() do
        {:ok, _row} -> {:cont, {:ok, :pass}}
        {:error, _changeset} = error -> {:halt, error}
      end
    end)
  end

  defp ensure_revision(%ArticleWorkingCopy{revision: revision}, revision), do: {:ok, :pass}
  defp ensure_revision(%ArticleWorkingCopy{}, _expected), do: {:error, :revision_conflict}

  defp require_transaction do
    if Repo.in_transaction?(), do: {:ok, :pass}, else: {:error, :transaction_required}
  end
end
