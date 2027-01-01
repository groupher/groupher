defmodule GroupherServer.CMS.DocTree.Publish.QueueRelease do
  @moduledoc """
  Executes the Queue, ArticlePublic, directory and Release core in one transaction.

      admitted Release -> deterministic plan -> select snapshots -> tree -> Release -> consume Queue

  This core registers the selected Snapshot for Review and publication Activity in the same transaction.
  The caller owns Gate for the site, notifications, other effects,
  Receipt and rollback on every error. This core is not a complete command.
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, Activity, CMS, Repo, ReviewBot}
  alias Accounts.Model.User
  alias CMS.Articles.{BindingInstances, Numbering, WorkingCopy.Snapshotter}
  alias CMS.Mentions

  alias CMS.DocTree.Publish.{
    AlignDefault,
    Affected,
    Approval,
    Lifecycle,
    PublicTree,
    Queue,
    Release,
    ReleaseResources,
    SelectPublic
  }

  alias CMS.DocTree.Publish.Queue.Dequeue

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticlePublic,
    Community,
    DocsPublishApprovalArticle,
    DocsPublishQueue,
    DocsQueueArticle,
    DocsQueueTreeChange
  }

  @doc "Runs the publishing core after the enclosing command has authorized all affected resources."
  def run(
        %Community{docs_collection_id: collection_id} = community,
        %DocsPublishQueue{} = queue,
        revision,
        %User{id: actor_id} = actor,
        command_id,
        operation_ref,
        impact_token
      )
      when is_binary(collection_id) and is_integer(revision) and revision >= 0 and
             is_integer(actor_id) and actor_id > 0 and
             is_binary(operation_ref) do
    with {:ok, command_id} <- Ecto.UUID.cast(command_id),
         {:ok, operation_ref} <- Ecto.UUID.cast(operation_ref),
         {:ok, queue} <- Queue.advance(community, queue, %{queue_revision: revision}, []),
         %User{} <- Repo.get(User, actor_id),
         ids <-
           Repo.all(
             from(m in DocsQueueArticle,
               where: m.queue_id == ^queue.id,
               order_by: m.article_id,
               select: m.article_id
             )
           ),
         changes <-
           Repo.all(
             from(c in DocsQueueTreeChange,
               where: c.queue_id == ^queue.id and c.collection_id == ^collection_id,
               order_by: c.node_id,
               lock: "FOR UPDATE"
             )
           ),
         true <- ids != [] or changes != [],
         {:ok, affected} <- Affected.lock(community, ids, changes),
         {:ok, :pass} <- CMS.Docs.Impact.verify(community, queue, actor, impact_token),
         deleted = affected.deleted,
         {:ok, locked} <- lock_content(community, queue, ids, affected),
         {:ok, lifecycles} <-
           Lifecycle.lock(community, affected.article_ids -- deleted, deleted),
         {:ok, :pass} <- Lifecycle.authorize_publish(community, actor, affected, lifecycles),
         {:ok, :pass} <- check_public_revisions(locked.rows),
         {:ok, plan} <- Approval.build_plan(community, queue, locked.rows, changes),
         changed_ids <- MapSet.new(changes, & &1.node_id),
         changed <- Enum.filter(plan.target, &MapSet.member?(changed_ids, &1.node_id)),
         {:ok, :pass} <-
           CMS.DocTree.Publish.NavigationTargets.verify(community, plan.target, changed),
         {:ok, snapshots, approval_id} <-
           select_snapshots(queue, locked, actor, command_id),
         approval_members <-
           Map.new(snapshots, fn {article_id, snapshot_id} ->
             {article_id, %{snapshot_id: snapshot_id}}
           end),
         {:ok, :pass} <- Release.validate_approval(queue, plan, approval_members, approval_id),
         {:ok, resources} <- ReleaseResources.lock(locked, snapshots),
         now = DateTime.utc_now(:second),
         {:ok, resources} <- prepare_bindings(resources, affected.bindings),
         {:ok, pairs} <- SelectPublic.batch_select(resources, actor, now),
         {:ok, _} <- AlignDefault.batch_align(community, pairs, actor),
         {:ok, updated} <- Lifecycle.batch_publish(lifecycles, ids, now),
         {:ok, :pass} <- update_article_states(pairs, now),
         {:ok, configs} <- review_configs(resources),
         inputs = publication_inputs(pairs, lifecycles, updated),
         {:ok, :pass} <- record_publications(community, inputs, actor, configs, operation_ref),
         published = Enum.map(inputs, &publication/1),
         {:ok, shared} <- Affected.published_elsewhere(community, deleted),
         withdrawn = Enum.reject(deleted, &MapSet.member?(shared, &1)),
         {:ok, :pass} <-
           remove_publications(
             community,
             withdrawn,
             lifecycles,
             now,
             operation_ref,
             actor,
             affected.bindings
           ),
         {:ok, _} <- PublicTree.apply(community, queue, revision, plan),
         {:ok, _} <- capture_public_mentions(pairs, published, actor, operation_ref),
         {:ok, :pass} <-
           CMS.Tickets.SourceVisibility.update_docs_in_transaction(
             community,
             affected.article_ids,
             actor,
             operation_ref
           ),
         {:ok, :pass} <- update_publication_counts(community, affected.article_ids),
         {:ok, recorded} <-
           Release.record(
             community,
             queue,
             revision,
             plan,
             published,
             deleted,
             approval_id,
             actor,
             now
           ),
         {:ok, _} <-
           CMS.DocTree.Publish.SubscriptionSource.capture(
             community,
             recorded.release,
             published,
             operation_ref
           ),
         {:ok, :pass} <-
           enqueue_release_events(
             community,
             inputs,
             deleted,
             recorded.release,
             operation_ref,
             affected
           ),
         {:ok, :pass} <- enqueue_tree_change(community, changes, operation_ref),
         {:ok, consumed} <-
           Queue.consume_release(
             community,
             queue,
             revision,
             recorded.release.id,
             published,
             operation_ref
           ),
         {:ok, _} <-
           CMS.SearchArtiments.SourceJoint.doc_release(
             recorded.release,
             published,
             deleted,
             operation_ref
           ),
         {:ok, _} <-
           CMS.DocTree.Effects.recheck_comment_notices(
             community,
             Enum.map(published, & &1.article_id) ++ deleted,
             operation_ref
           ) do
      {:ok,
       %{
         release: recorded.release,
         queue: consumed.queue,
         plan: plan,
         affected_article_ids: affected.article_ids,
         publications: published,
         deleted_article_ids: deleted
       }}
    else
      :error -> {:error, :invalid_docs_publish}
      nil -> {:error, :invalid_queue_actor}
      false -> {:error, :empty_docs_queue}
      {:error, _reason} = error -> error
    end
  end

  def run(_, _, _, _, _, _, _), do: {:error, :invalid_docs_publish}

  defp lock_content(_community, _queue, [], _affected), do: {:ok, %{rows: [], documents: []}}

  defp lock_content(community, queue, ids, affected) do
    Dequeue.load_locked(community, queue, ids, affected)
  end

  # Affected 已锁定所有文章。消费阶段会读到本次推进的新版本，只在选版前检查。
  defp check_public_revisions(rows) do
    if Enum.all?(
         rows,
         &(&1.member.base_publication_revision == &1.article.doc_publication_revision)
       ) do
      {:ok, :pass}
    else
      {:error, :public_conflict}
    end
  end

  defp select_snapshots(%DocsPublishQueue{approval_required: false}, locked, actor, command_id) do
    with {:ok, snapshots} <-
           Snapshotter.batch_freeze_locked(locked.rows, locked.documents, actor, command_id) do
      {:ok, Map.new(snapshots, &{&1.article_id, &1.id}), nil}
    end
  end

  defp select_snapshots(
         %DocsPublishQueue{approval_required: true, latest_approval_id: id},
         %{rows: rows},
         _actor,
         _command_id
       )
       when is_binary(id) do
    snapshots =
      Repo.all(
        from(a in DocsPublishApprovalArticle,
          where: a.approval_id == ^id,
          order_by: a.article_id,
          lock: "FOR SHARE"
        )
      )
      |> Map.new(&{&1.article_id, &1.snapshot_id})

    if Map.keys(snapshots) |> Enum.sort() == Enum.map(rows, & &1.article.id) do
      {:ok, snapshots, id}
    else
      {:error, :docs_approval_required}
    end
  end

  defp select_snapshots(_, _, _, _), do: {:error, :docs_approval_required}

  defp prepare_bindings([], _bindings), do: {:ok, []}

  defp prepare_bindings(resources, by_id) do
    bindings = Enum.map(resources, &Map.fetch!(by_id, &1.row.article.id))

    with {:ok, instances} <- BindingInstances.resolve_active_scopes_in_transaction(bindings),
         {:ok, numbered} <- Numbering.assign_binding_inner_ids(bindings),
         true <- length(numbered) == length(resources) and length(instances) == length(resources),
         true <-
           Enum.all?(Enum.zip([resources, numbered, instances]), fn {r, b, i} ->
             b.article_id == r.row.article.id and b.id == i.physical_binding_id
           end) do
      {:ok,
       Enum.map(Enum.zip([resources, numbered, instances]), fn {resource, binding, instance} ->
         %{resource | binding: binding, instance: instance}
       end)}
    else
      false -> {:error, :binding_scope_mismatch}
      {:error, _} = error -> error
    end
  end

  defp publication_inputs(pairs, lifecycles, updated) do
    Enum.map(pairs, fn {resource, public} ->
      id = resource.row.article.id

      %{
        resource: resource,
        public: public,
        lifecycle: Map.fetch!(updated, id),
        first_publish?: is_nil(Map.fetch!(lifecycles, id).first_published_at)
      }
    end)
  end

  defp publication(%{resource: resource, first_publish?: first_publish?}) do
    %{
      article_id: resource.row.article.id,
      snapshot_id: resource.snapshot.id,
      work_revision: resource.row.copy.revision,
      first_publish?: first_publish?
    }
  end

  defp record_publications(community, inputs, actor, configs, operation_ref) do
    first = for %{first_publish?: true, resource: r} <- inputs, do: r.row.article

    reviews =
      Enum.map(inputs, fn input ->
        trigger = if input.first_publish?, do: :publish, else: :edit
        {input.resource, input.lifecycle, trigger}
      end)

    activities =
      Enum.with_index(inputs, fn %{resource: resource}, index ->
        %{
          article_id: resource.row.article.id,
          community_id: community.id,
          inner_id: resource.binding.inner_id,
          title: resource.snapshot.title,
          snapshot_id: resource.snapshot.id,
          operation_index: index
        }
      end)

    with {:ok, :pass} <- CMS.ArticleStats.initialize_batch(first),
         {:ok, :pass} <-
           CMS.Review.RequestSubmission.register_docs_batch_in_transaction(
             reviews,
             configs,
             operation_ref
           ) do
      Activity.log_doc_publications_batch(activities, actor, operation_ref)
    end
  end

  defp capture_public_mentions(pairs, publications, actor, operation) do
    entries =
      Enum.zip_with(pairs, publications, fn {resource, public}, publication ->
        type = if publication.first_publish?, do: :publication, else: :edit
        {public, resource.snapshot, resource.binding, type}
      end)

    Mentions.capture_articles_in_transaction(entries, operation, actor.id)
  end

  defp update_publication_counts(community, article_ids) do
    users =
      Repo.all(
        from(user in User,
          join: author in CMS.Model.Author,
          on: author.user_id == user.id,
          join: article in Article,
          on: article.author_id == author.id,
          where: article.id in ^article_ids,
          distinct: true,
          order_by: user.id
        )
      )

    with {:ok, _} <- CMS.Communities.update_count_field(community, :doc) do
      Enum.reduce_while(users, {:ok, :pass}, fn user, _ ->
        case Accounts.publish_update_states(user, :doc) do
          {:ok, _} -> {:cont, {:ok, :pass}}
          {:error, _} = error -> {:halt, error}
        end
      end)
    end
  end

  defp enqueue_tree_change(_community, [], _operation_ref), do: {:ok, :pass}

  defp enqueue_tree_change(community, _changes, operation_ref) do
    CMS.DocTree.Effects.enqueue_invalidation(community, operation_ref)
  end

  defp review_configs([]), do: {:ok, []}
  defp review_configs(_), do: ReviewBot.configs_for_target(nil, :article)

  defp update_article_states(pairs, now) do
    grouped =
      Enum.group_by(pairs, fn {resource, _public} ->
        article = resource.row.article
        attrs = if is_nil(article.active_at), do: %{active_at: now}, else: %{}

        if resource.previous && resource.previous.snapshot_id != resource.snapshot.id &&
             not article.is_edited do
          Map.put(attrs, :is_edited, true)
        else
          attrs
        end
      end)

    grouped
    |> Map.delete(%{})
    |> Enum.reduce_while({:ok, :pass}, fn {attrs, rows}, _ ->
      ids = Enum.map(rows, fn {resource, _public} -> resource.row.article.id end)
      query = from(a in Article, where: a.id in ^ids and a.thread == :doc)
      updates = Map.put(attrs, :updated_at, now) |> Map.to_list()

      case Repo.update_all(query, set: updates) do
        {count, _} when count == length(ids) -> {:cont, {:ok, :pass}}
        _ -> {:halt, {:error, :invalid_doc_identity}}
      end
    end)
  end

  defp remove_publications(community, ids, lifecycles, now, operation_ref, actor, bindings) do
    with {:ok, :pass} <- withdraw_pages(community, ids, lifecycles, now, actor, bindings) do
      CMS.Review.RequestSubmission.mark_docs_changed_batch_in_transaction(ids, operation_ref)
    end
  end

  defp withdraw_pages(community, ids, lifecycles, now, actor, bindings) do
    Enum.reduce_while(ids, {:ok, :pass}, fn id, _ ->
      binding = bindings[id]

      public = Repo.one(from(p in ArticlePublic, where: p.article_id == ^id, lock: "FOR UPDATE"))

      case {binding, public} do
        {%ArticleBinding{}, %ArticlePublic{}} ->
          with {:ok, _} <-
                 CMS.DocTree.DefaultCopy.ensure(community, id, public.snapshot_id, actor),
               {:ok, _} <- Repo.delete(public),
               {:ok, _} <- Lifecycle.deleted(lifecycles[id], now),
               {:ok, _} <- Mentions.remove_source_in_transaction({:article, id}) do
            {:cont, {:ok, :pass}}
          else
            {:error, _reason} = error -> {:halt, error}
          end

        _ ->
          {:halt, {:error, :docs_public_page_not_published}}
      end
    end)
  end

  defp enqueue_release_events(community, inputs, deleted_ids, release, operation_ref, affected) do
    deleted_bindings = Enum.map(deleted_ids, &Map.fetch!(affected.bindings, &1))

    first =
      for %{first_publish?: true, resource: resource} <- inputs do
        {resource.row.article, resource.snapshot, resource.binding, resource.instance}
      end

    with {:ok, _} <-
           CMS.Articles.Effects.enqueue_docs_release(
             community,
             inputs,
             deleted_bindings,
             release,
             operation_ref
           ),
         {:ok, _} <-
           CMS.Articles.Effects.enqueue_first_publish_notifications(
             community,
             first,
             release.published_by_id,
             release.published_at,
             operation_ref
           ) do
      {:ok, :pass}
    end
  end
end
