defmodule GroupherServer.CMS.Articles.Effects.Outbox do
  @moduledoc """
  Records Article effect intents inside the caller-owned transaction.

  Payloads contain stable resource identity and versioned business data. They
  never persist a module, function, argument tuple, struct, PID, or callback.

      Article Command / Workflow
        -> Effects.Outbox
        -> CMS.Outbox event
  """

  require Logger

  import Ecto.Query
  alias GroupherServer.{Accounts, Activity, CMS, Jobs, Repo}
  alias CMS.Outbox.DedupeKey

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticlePublic,
    ArticleSnapshot,
    Author,
    BindingInstance,
    Community,
    CommunityAdmin,
    CommunityLifecycle,
    DocsCollection,
    DocsRelease,
    DocsTreeNode
  }

  alias Accounts.Model.User

  @doc "在原文章提及事务登记可靠领取任务。"
  def enqueue_mention(event) do
    CMS.Outbox.send(%{
      event: "article.inbox_delivery",
      worker: Jobs.CMSMentionNotifier,
      resource_type: "article_notice",
      resource_id: event.id,
      operation_ref: event.meta.operation_ref,
      dedupe_key: DedupeKey.encode([event.id]),
      data: %{"origin_ref" => event.id}
    })
  end

  @doc "Records the first selected public Snapshot for an admitted Binding."
  def published(binding, community, snapshot, operation_ref) do
    publication("article.published", binding, community, snapshot, operation_ref, nil)
  end

  @doc "Records a newly selected public Snapshot for an admitted Binding."
  def updated(binding, community, snapshot, operation_ref) do
    publication("article.updated", binding, community, snapshot, operation_ref, nil)
  end

  @doc "Records a first Docs publication using its sealed site Release."
  def release_published(binding, community, snapshot, release, operation_ref) do
    release_publication("article.published", binding, community, snapshot, release, operation_ref)
  end

  @doc "Records a later Docs publication using its sealed site Release."
  def release_updated(binding, community, snapshot, release, operation_ref) do
    release_publication("article.updated", binding, community, snapshot, release, operation_ref)
  end

  @doc "Records public projection work for the exact selected Public head."
  def projections_selected(
        %ArticleBinding{article_id: id} = binding,
        %ArticlePublic{article_id: id} = public,
        first_publish?,
        operation_ref
      )
      when is_boolean(first_publish?) and is_binary(operation_ref) do
    send_article(
      "article.projections",
      id,
      operation_ref,
      DedupeKey.encode([
        binding.community_id,
        binding.inner_id,
        operation_ref,
        public.snapshot_id
      ]),
      %{
        first_publish?: first_publish?,
        community_id: binding.community_id,
        inner_id: binding.inner_id,
        published_by_id: public.published_by_id,
        snapshot_id: public.snapshot_id
      }
    )
  end

  def projections_selected(_, _, _, _), do: invalid_arguments()

  @doc "Records one Binding visibility transition with its frozen cache scope."
  def visibility_changed(binding, community, operation_ref) do
    visibility("article.visibility_changed", binding, community, operation_ref, nil)
  end

  @doc "Records one Binding review transition with its frozen cache scope."
  def review_changed(binding, community, operation_ref) do
    visibility("article.review_changed", binding, community, operation_ref, nil)
  end

  @doc "Records a Docs removal under the actual sealed site Release."
  def release_removed(
        binding,
        %Community{id: community_id} = community,
        %DocsRelease{id: release_id, community_id: community_id, sealed: true},
        operation_ref
      )
      when is_integer(release_id) and release_id > 0 do
    visibility("article.visibility_changed", binding, community, operation_ref, release_id)
  end

  def release_removed(_, _, _, _), do: invalid_arguments()

  defp release_publication(
         event,
         binding,
         %Community{id: community_id} = community,
         snapshot,
         %DocsRelease{id: release_id, community_id: community_id, sealed: true},
         operation_ref
       )
       when is_integer(release_id) and release_id > 0 do
    publication(event, binding, community, snapshot, operation_ref, release_id)
  end

  defp release_publication(_, _, _, _, _, _), do: invalid_arguments()

  defp publication(
         event,
         %ArticleBinding{article_id: id, community_id: community_id} = binding,
         %Community{id: community_id} = community,
         %ArticleSnapshot{article_id: id} = snapshot,
         operation_ref,
         release_id
       )
       when is_binary(id) and is_binary(operation_ref) do
    data = Map.merge(scope_data(binding, community), %{snapshot_id: snapshot.id})
    dimensions = [community.id, binding.inner_id, operation_ref, snapshot.id]

    send_article(
      event,
      id,
      operation_ref,
      effect_key(dimensions, release_id),
      with_release(data, release_id)
    )
  end

  defp publication(_, _, _, _, _, _), do: invalid_arguments()

  defp visibility(
         event,
         %ArticleBinding{article_id: id, community_id: community_id} = binding,
         %Community{id: community_id} = community,
         operation_ref,
         release_id
       )
       when is_binary(id) and is_binary(operation_ref) do
    dimensions = [community.id, binding.inner_id, operation_ref]

    send_article(
      event,
      id,
      operation_ref,
      effect_key(dimensions, release_id),
      with_release(scope_data(binding, community), release_id)
    )
  end

  defp visibility(_, _, _, _, _), do: invalid_arguments()

  defp scope_data(binding, community) do
    %{
      community: community.slug,
      community_id: community.id,
      thread: binding.thread,
      inner_id: binding.inner_id,
      article_id: binding.article_id
    }
  end

  defp with_release(data, nil), do: data
  defp with_release(data, release_id), do: Map.put(data, :release_id, release_id)
  defp effect_key(dimensions, nil), do: DedupeKey.encode(dimensions)
  defp effect_key(dimensions, release_id), do: DedupeKey.encode(dimensions ++ [release_id])

  defp send_article(event, article_id, operation_ref, dedupe_key, data) do
    CMS.Outbox.send(article_attrs(event, article_id, operation_ref, dedupe_key, data))
  end

  defp article_attrs(event, article_id, operation_ref, dedupe_key, data) do
    %{
      event: event,
      worker: Jobs.CMSOutboxArticle,
      resource_type: "article",
      resource_id: article_id,
      operation_ref: operation_ref,
      dedupe_key: dedupe_key,
      data: data
    }
  end

  defp invalid_arguments, do: {:error, :invalid_article_effect_arguments}

  @doc "已封存发布的逐篇事实按原成员顺序登记。"
  def enqueue_docs_release(
        %Community{id: site} = community,
        inputs,
        deleted_bindings,
        %DocsRelease{id: id, community_id: site, sealed: true},
        operation_ref
      )
      when is_integer(id) and id > 0 and is_binary(operation_ref) and
             is_list(inputs) and is_list(deleted_bindings) do
    publications =
      Enum.map(inputs, fn
        %{
          resource: %{
            row: %{article: %Article{id: article_id}},
            binding: %ArticleBinding{article_id: article_id, community_id: ^site} = binding,
            snapshot: %ArticleSnapshot{article_id: article_id} = snapshot
          },
          first_publish?: first?
        }
        when is_boolean(first?) ->
          event = if first?, do: "article.published", else: "article.updated"
          dimensions = [site, binding.inner_id, operation_ref, snapshot.id]
          data = Map.put(scope_data(binding, community), :snapshot_id, snapshot.id)

          article_attrs(
            event,
            article_id,
            operation_ref,
            effect_key(dimensions, id),
            with_release(data, id)
          )

        _ ->
          nil
      end)

    removals =
      Enum.map(deleted_bindings, fn
        %ArticleBinding{article_id: article_id, community_id: ^site} = binding ->
          dimensions = [site, binding.inner_id, operation_ref]

          article_attrs(
            "article.visibility_changed",
            article_id,
            operation_ref,
            effect_key(dimensions, id),
            with_release(scope_data(binding, community), id)
          )

        _ ->
          nil
      end)

    rows = publications ++ removals

    if Enum.any?(rows, &is_nil/1) do
      invalid_arguments()
    else
      with {:ok, events} <- CMS.Outbox.send_batch(rows),
           {:ok, _} <- invalidate_public_peers(Enum.take(events, length(publications)), site) do
        {:ok, events}
      end
    end
  end

  def enqueue_docs_release(_, _, _, _, _), do: invalid_arguments()

  # 发布命令已持有文章锁。在同一事务冻结受众，投递时不再按可变目录重新查询。
  defp invalidate_public_peers([], _site), do: {:ok, []}

  defp invalidate_public_peers(events, site) do
    ids = Enum.map(events, & &1.resource_id)
    states = CMS.Communities.Lifecycle.readable_states(:public)

    peers =
      Repo.all(
        from(node in DocsTreeNode,
          join: collection in DocsCollection,
          on:
            collection.id == node.collection_id and collection.community_id == node.community_id,
          join: binding in ArticleBinding,
          on: binding.article_id == node.doc_id and binding.community_id == node.community_id,
          join: community in Community,
          on: community.id == binding.community_id,
          join: lifecycle in CommunityLifecycle,
          on: lifecycle.community_id == community.id and lifecycle.state in ^states,
          where:
            node.doc_id in ^ids and node.community_id != ^site and node.stage == :public and
              node.type == :page and binding.thread == :doc and is_nil(collection.archived_at),
          distinct: true,
          order_by: [binding.article_id, community.id],
          select:
            {binding.article_id,
             %{
               community: community.slug,
               community_id: community.id,
               inner_id: binding.inner_id
             }}
        )
      )
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    events
    |> Enum.flat_map(fn event ->
      Enum.flat_map(Map.get(peers, event.resource_id, []), fn peer ->
        key = DedupeKey.encode([event.id, peer.community_id])

        scoped = %{
          event
          | data:
              Map.merge(event.data, %{
                "release_community_id" => site,
                "community" => peer.community,
                "community_id" => peer.community_id,
                "inner_id" => peer.inner_id
              })
        }

        [
          %{
            event: "press.cache_invalidation",
            worker: Jobs.CMSOutboxPress,
            resource_type: "community",
            resource_id: peer.community_id,
            operation_ref: event.operation_ref,
            dedupe_key: key,
            data: %{}
          },
          %{
            event: "article.cdn_purge",
            worker: Jobs.CMSOutboxCDN,
            resource_type: event.resource_type,
            resource_id: event.resource_id,
            operation_ref: event.operation_ref,
            dedupe_key: key,
            data: child_data(scoped)
          }
        ]
      end)
    end)
    |> CMS.Outbox.send_batch()
  end

  @doc "首发通知使用选版阶段已锁定的绑定与实例，原始接收人只冻结一次。"
  def enqueue_first_publish_notifications(%Community{}, [], _, _, _) do
    CMS.Outbox.send_batch([])
  end

  def enqueue_first_publish_notifications(
        %Community{} = community,
        entries,
        actor_id,
        %DateTime{} = occurred_at,
        operation_ref
      )
      when is_list(entries) and is_integer(actor_id) and is_binary(operation_ref) do
    with true <- Repo.in_transaction?(),
         true <- Enum.all?(entries, &valid_entry?(&1, community)) do
      ids = Enum.map(entries, fn {article, _, _, _} -> article.id end)
      keys = Enum.map(ids, &DedupeKey.encode([&1, community.id]))

      originals =
        Repo.all(
          from(e in CMS.Outbox.Event,
            where:
              e.event == "article.first_published_notification" and e.resource_type == "article" and
                e.resource_id in ^ids and e.dedupe_key in ^keys,
            order_by: [e.resource_id, e.dedupe_key],
            lock: "FOR UPDATE"
          )
        )
        |> Map.new(&{{&1.resource_id, &1.dedupe_key}, &1})

      fresh =
        Enum.reject(entries, fn {article, _, _, _} ->
          Map.has_key?(originals, {article.id, DedupeKey.encode([article.id, community.id])})
        end)

      {recipients, authors} = notification_audience(community, fresh)

      entries
      |> Enum.reduce_while({:ok, []}, fn {article, snapshot, _, instance}, {:ok, acc} ->
        key = DedupeKey.encode([article.id, community.id])

        identity =
          notification_identity(article, community, snapshot, actor_id, occurred_at, instance)

        original = originals[{article.id, key}]

        result =
          if original do
            publication_data(original, identity, operation_ref, community, snapshot)
          else
            freeze_notification(
              identity,
              community,
              snapshot,
              recipients,
              authors[article.author_id]
            )
          end

        case result do
          {:ok, data} ->
            attrs =
              article_attrs(
                "article.first_published_notification",
                article.id,
                operation_ref,
                key,
                data
              )

            {:cont, {:ok, [attrs | acc]}}

          error ->
            {:halt, error}
        end
      end)
      |> case do
        {:ok, attrs} -> CMS.Outbox.send_batch(Enum.reverse(attrs))
        error -> error
      end
    else
      false ->
        if Repo.in_transaction?(), do: invalid_arguments(), else: {:error, :transaction_required}
    end
  end

  def enqueue_first_publish_notifications(_, _, _, _, _), do: invalid_arguments()

  defp valid_entry?(
         {%Article{id: id}, %ArticleSnapshot{article_id: id},
          %ArticleBinding{id: binding, article_id: id, community_id: site, thread: :doc},
          %BindingInstance{
            physical_binding_id: binding,
            article_id: id,
            community_id: site,
            community_ref: ref,
            closed_at: nil
          }},
         %Community{id: site, ref: ref}
       ) do
    is_binary(ref)
  end

  defp valid_entry?(_, _), do: false

  defp notification_audience(_, []), do: {[], %{}}

  defp notification_audience(community, entries) do
    ids = Enum.map(entries, fn {article, _, _, _} -> article.author_id end)

    recipients =
      Repo.all(
        from(a in CommunityAdmin,
          where: a.community_id == ^community.id,
          select: a.user_id,
          order_by: a.user_id
        )
      )
      |> Enum.uniq()

    authors =
      Repo.all(
        from(a in Author,
          join: u in User,
          on: u.id == a.user_id,
          where: a.id in ^ids,
          select: {a.id, u}
        )
      )
      |> Map.new()

    {recipients, authors}
  end

  defp notification_identity(article, community, snapshot, actor_id, occurred_at, instance) do
    %{
      "article_id" => article.id,
      "community_id" => community.id,
      "snapshot_id" => snapshot.id,
      "thread" => to_string(article.thread),
      "author_id" => article.author_id,
      "published_by_id" => actor_id,
      "occurred_at" => DateTime.to_iso8601(occurred_at),
      "binding_instance_id" => instance.id
    }
  end

  @doc "Freezes first-publish notification recipients and payload in the publish transaction."
  def enqueue_first_publish_notification(
        %Article{id: article_id} = article,
        %Community{} = community,
        %ArticleSnapshot{article_id: article_id} = snapshot,
        actor_id,
        %DateTime{} = occurred_at,
        operation_ref
      )
      when is_binary(operation_ref) and is_integer(actor_id) do
    dedupe_key = DedupeKey.encode([article.id, community.id])

    with %ArticleBinding{} = binding <-
           Repo.get_by(ArticleBinding, article_id: article.id, community_id: community.id),
         {:ok, [instance]} <-
           CMS.Articles.BindingInstances.resolve_active_scopes_in_transaction([binding]),
         identity =
           notification_identity(article, community, snapshot, actor_id, occurred_at, instance),
         {:ok, original} <- CMS.Outbox.first_publication(article.id, dedupe_key),
         {:ok, data} <- publication_data(original, identity, operation_ref, community, snapshot) do
      CMS.Outbox.send(%{
        event: "article.first_published_notification",
        worker: Jobs.CMSOutboxArticle,
        resource_type: "article",
        resource_id: article.id,
        operation_ref: operation_ref,
        dedupe_key: dedupe_key,
        data: data
      })
    else
      nil -> {:error, :first_publication_binding_not_found}
      {:error, _} = error -> error
    end
  end

  def enqueue_first_publish_notification(_, _, _, _, _, _), do: invalid_arguments()

  defp publication_data(nil, identity, _, community, snapshot) do
    recipients =
      Repo.all(
        from(admin in CommunityAdmin,
          where: admin.community_id == ^community.id,
          select: admin.user_id,
          order_by: admin.user_id
        )
      )
      |> Enum.uniq()

    case Repo.one(
           from(author in Author,
             join: user in User,
             on: user.id == author.user_id,
             where: author.id == ^identity["author_id"],
             select: user
           )
         ) do
      author -> freeze_notification(identity, community, snapshot, recipients, author)
    end
  end

  defp publication_data(original, identity, operation_ref, _, _) do
    ref = original.data["occurrence_ref"]

    if original.operation_ref == operation_ref and Ecto.UUID.cast(ref) == {:ok, ref} and
         Map.take(original.data, Map.keys(identity)) == identity do
      {:ok, original.data}
    else
      {:error, :first_publication_identity_conflict}
    end
  end

  defp freeze_notification(identity, community, snapshot, recipients, %User{} = author) do
    {:ok,
     Map.merge(identity, %{
       "community_slug" => community.slug,
       "title" => snapshot.title || "",
       "digest" => Map.get(snapshot, :digest) || snapshot.title || "",
       "author" => author |> CMS.Model.Embeds.User.from_account_user() |> Map.from_struct(),
       "occurrence_ref" => Ecto.UUID.generate(),
       "notify_user_ids" => recipients
     })}
  end

  defp freeze_notification(_, _, _, _, nil), do: {:error, :first_publish_author_not_found}

  @doc "Atomically fans out external effects with replay-stable child identities."
  def dispatch(event) do
    Repo.transact_result(fn ->
      operation_ref = event.operation_ref

      with {:ok, press} <-
             register_child(event.id, %{
               event: "press.cache_invalidation",
               worker: Jobs.CMSOutboxPress,
               resource_type: "community",
               resource_id: event.data["community_id"],
               operation_ref: operation_ref,
               dedupe_key: DedupeKey.encode([event.id]),
               data: %{}
             }),
           {:ok, search} <-
             GroupherServer.Search.legacy_intent(fn ->
               child(event, "article.search_sync", Jobs.CMSOutboxSearch)
             end),
           {:ok, cdn} <- child(event, "article.cdn_purge", Jobs.CMSOutboxCDN) do
        children = %{press: press, cdn: cdn}

        children =
          if search == :suppressed, do: children, else: Map.put(children, :search, search)

        {:ok,
         %{
           registered: Map.new(children, fn {type, child} -> {type, child.id} end),
           failed_child_ids:
             children |> Map.values() |> Enum.filter(&(&1.status == :failed)) |> Enum.map(& &1.id)
         }}
      end
    end)
  end

  defp child(event, type, worker) do
    register_child(event.id, %{
      event: type,
      worker: worker,
      resource_type: event.resource_type,
      resource_id: event.resource_id,
      operation_ref: event.operation_ref,
      dedupe_key: DedupeKey.encode([event.id]),
      data: child_data(event)
    })
  end

  defp child_data(%{event: type, data: data})
       when type in ["article.visibility_changed", "article.review_changed"] do
    data
    |> Map.put("source_event", type)
    |> Map.put("snapshot_id", nil)
  end

  defp child_data(event), do: Map.put(event.data, "source_event", event.event)

  defp register_child(parent_id, attrs) do
    case CMS.Outbox.send(attrs) do
      {:error, {:outbox_effect_dead, child_id}} ->
        # send/1 has already checked this exact version and business projection.
        # Registration is complete; only the child's recovery owner may reset it.
        Logger.warning("CMS Article fanout retained a dead child",
          parent_event_id: parent_id,
          child_event_id: child_id,
          child_event: attrs.event
        )

        {:ok, Repo.get!(CMS.Outbox.Event, child_id)}

      result ->
        result
    end
  end

  @doc "Records one Article activity in the caller-owned transaction."
  def activity(resource, event, opts), do: Activity.log(resource, event, opts)

  @doc "Projects immutable business fields for duplicate Outbox comparison."
  def payload_projection(event, data) do
    case event do
      "article.cdn_purge" ->
        source =
          if Map.has_key?(data, "release_community_id"), do: ["release_community_id"], else: []

        project_with_release(
          data,
          source ++
            [
              "source_event",
              "community",
              "community_id",
              "thread",
              "inner_id",
              "snapshot_id"
            ]
        )

      "article.inbox_delivery" ->
        CMS.Comments.NoticeOutbox.payload_projection(data)

      "article.first_published_notification" ->
        CMS.Outbox.Event.project_fields(data, [
          "article_id",
          "binding_instance_id",
          "community_id",
          "community_slug",
          "thread",
          "title",
          "digest",
          "author_id",
          "author",
          "published_by_id",
          "snapshot_id",
          "occurrence_ref",
          "occurred_at",
          "notify_user_ids"
        ])

      "article.projections" ->
        CMS.Outbox.Event.project_fields(data, [
          "first_publish?",
          "community_id",
          "inner_id",
          "published_by_id",
          "snapshot_id"
        ])

      "article.published" ->
        project_with_release(data, [
          "community",
          "community_id",
          "thread",
          "inner_id",
          "article_id",
          "snapshot_id"
        ])

      "article.review_changed" ->
        CMS.Outbox.Event.project_fields(data, ["community", "community_id", "thread", "inner_id"])

      "article.search_sync" ->
        project_with_release(data, ["source_event", "community_id", "snapshot_id"])

      "article.updated" ->
        project_with_release(data, [
          "community",
          "community_id",
          "thread",
          "inner_id",
          "article_id",
          "snapshot_id"
        ])

      "article.visibility_changed" ->
        project_with_release(data, ["community", "community_id", "thread", "inner_id"])

      _ ->
        {:error, {:outbox_event_owner_missing, event}}
    end
  end

  defp project_with_release(data, fields) do
    case CMS.Outbox.Event.project_fields(data, fields) do
      {:ok, projected} -> {:ok, Map.put(projected, "release_id", Map.get(data, "release_id"))}
      {:error, _reason} = error -> error
    end
  end
end
