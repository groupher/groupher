defmodule GroupherServer.CMS.Articles.Trash do
  @moduledoc """
  Owns stable ordinary-Article Trash membership and aggregate destruction.

      stable Article -> Lifecycle :deleted -> TrashedArticle
                     -> restore or permanent aggregate deletion

  Docs Trash belongs to the workspace commands. Ordinary Trash retains the
  WorkingCopy/Public/Snapshot aggregate until permanent deletion.
  """

  import Ecto.Query, warn: false

  alias GroupherServer.{Activity, AlertWall, CMS, Repo, Pagi}
  alias CMS.Articles.ErrorCat, as: ArticleErrorCat
  alias CMS.Articles.{Effects, Lifecycle, Bindings}
  alias CMS.Communities.Tags.Stats

  alias CMS.Model.{
    Article,
    Author,
    ArticleBinding,
    ArticleBindingTag,
    ArticlePublic,
    Comment,
    Community,
    CommunityTag,
    TrashAction,
    TrashedArticle,
    DocsTrashedArticle,
    DocsTrashedTreeNode
  }

  alias Helper.ORM
  alias Helper.ORM.Pagi.{Order}
  alias Pagi.Params

  @default_retention_days 30

  @doc "Excludes stable Articles with an active ordinary Trash membership."
  @spec not_trashed_scope(Ecto.Queryable.t(), atom()) :: Ecto.Query.t()
  def not_trashed_scope(queryable, _thread) do
    from(article in queryable,
      as: :article,
      where:
        not exists(
          from(item in TrashedArticle,
            where: item.article_id == parent_as(:article).id,
            select: 1
          )
        )
    )
  end

  @doc "Returns whether one stable Article currently belongs to Trash."
  @spec trashed_article?(map()) :: boolean()
  def trashed_article?(%{article_id: article_id}) when is_binary(article_id) do
    Repo.exists?(from(item in TrashedArticle, where: item.article_id == ^article_id))
  end

  def trashed_article?(%Article{id: article_id}) do
    Repo.exists?(from(item in TrashedArticle, where: item.article_id == ^article_id))
  end

  def trashed_article?(_article), do: false

  @doc "Creates the shared audit/grouping row for a Trash operation."
  @spec create_action(Community.t(), term(), map()) :: {:ok, TrashAction.t()} | {:error, term()}
  def create_action(%Community{} = community, actor, attrs) do
    now = DateTime.utc_now(:second)
    retention_days = Map.get(attrs, :retention_days, @default_retention_days)

    ORM.create(TrashAction, %{
      community_id: community.id,
      actor_id: actor_id(actor),
      root_type: attrs.root_type |> to_string(),
      root_ref: to_string(attrs.root_ref),
      deleted_at: now,
      scheduled_permanent_deletion_at: DateTime.add(now, retention_days, :day)
    })
  end

  @doc "Deletes an empty TrashAction after its final membership is removed."
  @spec delete_empty_action(pos_integer()) :: {:ok, :pass} | {:error, term()}
  def delete_empty_action(action_id) do
    occupied? =
      Enum.any?([TrashedArticle, DocsTrashedArticle, DocsTrashedTreeNode], fn model ->
        Repo.exists?(from(item in model, where: item.trash_action_id == ^action_id))
      end)

    if occupied? do
      {:ok, :pass}
    else
      case Repo.get(TrashAction, action_id) do
        nil -> {:ok, :pass}
        action -> action |> Repo.delete() |> normalize_delete()
      end
    end
  end

  @doc "Moves one ordinary stable Article into Trash without deleting its workspace."
  @spec trash(Article.t() | map(), term(), keyword()) ::
          {:ok, TrashedArticle.t()} | {:error, term()}
  def trash(article, actor, opts \\ [])

  def trash(%{article_id: article_id, community: %Community{} = community}, actor, opts)
      when is_binary(article_id) do
    trash(Repo.get(Article, article_id), actor, Keyword.put(opts, :community, community))
  end

  def trash(%{article_id: article_id}, actor, opts) when is_binary(article_id) do
    trash(Repo.get(Article, article_id), actor, opts)
  end

  def trash(%Article{thread: :doc}, _actor, _opts) do
    {:error,
     CMS.Articles.ErrorCat.custom("Doc Trash is owned by the branch-scoped Docs Tree lifecycle")}
  end

  def trash(%Article{} = article, actor, opts) do
    with {:ok, community} <- explicit_community(opts) do
      CMS.Gate.with_community_check(actor, :delete, community, article, fn canonical ->
        case Repo.get_by(TrashedArticle, article_id: canonical.id) do
          %TrashedArticle{} = item -> {:ok, item}
          nil -> create_trash_membership(canonical, actor, opts)
        end
      end)
    end
  end

  def trash(_article, _actor, _opts) do
    {:error, CMS.Articles.ErrorCat.article_not_found("article not found")}
  end

  @doc "Creates Trash membership from a Gate-canonical Article in the caller's transaction."
  @spec trash_loaded(map(), term(), keyword()) ::
          {:ok, TrashedArticle.t()} | {:error, term()}
  def trash_loaded(%{community: %Community{}, thread: thread} = article, actor, opts)
      when thread in [:post, :blog, :changelog] and is_list(opts) do
    case Repo.get_by(TrashedArticle, article_id: article.id) do
      %TrashedArticle{} = item -> {:ok, item}
      nil -> create_trash_membership(article, actor, opts)
    end
  end

  def trash_loaded(_article, _actor, _opts) do
    {:error, CMS.Articles.ErrorCat.article_not_found()}
  end

  @doc "Restores one ordinary Article membership or delegates branch-local Doc restore."
  @spec restore(Ecto.UUID.t() | TrashedArticle.t(), term(), keyword()) ::
          {:ok, Article.t()} | {:error, term()}
  def restore(item_or_id, actor, opts \\ [])

  def restore(item_or_id, actor, opts) do
    with {:ok, opts} <- validate_operation_ref_opts(opts),
         {:ok, %TrashedArticle{} = item} <- resolve_item(item_or_id),
         %Article{} = article <- Repo.get(Article, item.article_id),
         %Community{} = community <- Repo.get(Community, item.community_id) do
      CMS.Gate.with_community_check(actor, :restore, community, article, fn canonical ->
        with {:ok, lifecycle} <- Lifecycle.lock(canonical),
             {:ok, _lifecycle} <- Lifecycle.transition(lifecycle, item.restore_state),
             {:ok, _deleted} <- Repo.delete(item),
             {:ok, _ticket_effect} <-
               reconcile_linked_tickets(
                 canonical,
                 community,
                 actor,
                 Keyword.fetch!(opts, :operation_ref),
                 :post_restore
               ),
             {:ok, _} <- update_tag_stats(canonical, 1),
             {:ok, _} <- update_community_count(canonical, community),
             {:ok, _} <- delete_empty_action(item.trash_action_id),
             {:ok, %{inner_id: inner_id}} <-
               Bindings.get(%{article_id: canonical.id}, community) do
          _ = CMS.SearchArtiments.Indexer.enqueue_upsert(canonical)
          {:ok, Map.put(canonical, :inner_id, inner_id)}
        end
      end)
    else
      nil -> {:error, CMS.Articles.ErrorCat.article_not_found("article not found")}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "Restores an ordinary Trash membership from a Gate-canonical Article in the caller's transaction."
  @spec restore_loaded(TrashedArticle.t(), map(), term(), keyword()) ::
          {:ok, Article.t()} | {:error, term()}
  def restore_loaded(%TrashedArticle{} = item, canonical, actor, opts \\ []) do
    with {:ok, opts} <- validate_operation_ref_opts(opts),
         %Community{} = community <- Repo.get(Community, item.community_id),
         {:ok, lifecycle} <- Lifecycle.lock(canonical),
         {:ok, _lifecycle} <- Lifecycle.transition(lifecycle, item.restore_state),
         {:ok, _deleted} <- Repo.delete(item),
         {:ok, _ticket_effect} <-
           reconcile_linked_tickets(
             canonical,
             community,
             actor,
             Keyword.fetch!(opts, :operation_ref),
             :post_restore
           ),
         {:ok, _} <- update_tag_stats(canonical, 1),
         {:ok, _} <- update_community_count(canonical, community),
         {:ok, _} <- delete_empty_action(item.trash_action_id),
         {:ok, %{inner_id: inner_id}} <- Bindings.get(%{article_id: canonical.id}, community) do
      _ = CMS.SearchArtiments.Indexer.enqueue_upsert(canonical)
      {:ok, Map.put(canonical, :inner_id, inner_id)}
    else
      nil -> {:error, CMS.Articles.ErrorCat.article_not_found("article not found")}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "Permanently deletes one trashed aggregate or delegates a Doc branch deletion."
  @spec permanently_delete(
          Ecto.UUID.t() | TrashedArticle.t(),
          term(),
          keyword()
        ) ::
          {:ok, map() | :done} | {:error, term()}
  def permanently_delete(item_or_id, actor, opts \\ [])

  def permanently_delete(item_or_id, actor, opts) do
    with {:ok, opts} <- validate_operation_ref_opts(opts),
         {:ok, %TrashedArticle{} = item} <- resolve_item(item_or_id),
         %Article{} = article <- Repo.get(Article, item.article_id),
         %Community{} = community <- Repo.get(Community, item.community_id) do
      CMS.Gate.with_community_check(
        actor,
        :permanently_delete,
        community,
        article,
        fn canonical ->
          action_id = item.trash_action_id

          comment_ids =
            Repo.all(from(c in Comment, where: c.article_id == ^canonical.id, select: c.id))

          with {:ok, :pass} <-
                 unlink_ticket_sources_before_delete(
                   canonical,
                   community,
                   actor,
                   Keyword.fetch!(opts, :operation_ref)
                 ),
               {:ok, lifecycle} <- Lifecycle.lock(canonical),
               {:ok, _lifecycle} <- Lifecycle.transition(lifecycle, :destroy),
               {:ok, :terminated} <- CMS.Interactions.terminate("article", [canonical.id]),
               {:ok, :terminated} <- CMS.Interactions.terminate("comment", comment_ids),
               {:ok, _event} <-
                 activity(canonical, :permanently_deleted, actor, item.trash_action,
                   source: activity_source(opts),
                   operation_ref: Keyword.fetch!(opts, :operation_ref)
                 ),
               {:ok, _mention_endpoints} <-
                 CMS.ArtimentMentions.mark_deleted(%{
                   type: canonical.thread,
                   article_id: canonical.id
                 }),
               {:ok, _history} <-
                 CMS.Articles.RetainedHistory.remove_workspace(canonical, item.community_id),
               {:ok, _} <- delete_empty_action(action_id) do
            _ = CMS.SearchArtiments.Indexer.enqueue_delete(canonical)
            {:ok, %{done: true, article_id: canonical.id}}
          end
        end
      )
    else
      nil -> {:error, CMS.Articles.ErrorCat.article_not_found("article not found")}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "Permanently deletes a Gate-canonical trashed Article in the caller's transaction."
  @spec permanently_delete_loaded(TrashedArticle.t(), map(), term(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def permanently_delete_loaded(%TrashedArticle{} = item, canonical, actor, opts) do
    action_id = item.trash_action_id

    comment_ids =
      Repo.all(
        from(comment in Comment, where: comment.article_id == ^canonical.id, select: comment.id)
      )

    with {:ok, opts} <- validate_operation_ref_opts(opts),
         {:ok, :pass} <-
           unlink_ticket_sources_before_delete(
             canonical,
             Repo.get(Community, item.community_id),
             actor,
             Keyword.fetch!(opts, :operation_ref)
           ),
         {:ok, lifecycle} <- Lifecycle.lock(canonical),
         {:ok, _lifecycle} <- Lifecycle.transition(lifecycle, :destroy),
         {:ok, :terminated} <- CMS.Interactions.terminate("article", [canonical.id]),
         {:ok, :terminated} <- CMS.Interactions.terminate("comment", comment_ids),
         {:ok, :pass} <-
           AlertWall.mark_target_deleted_in_transaction(
             :article,
             to_string(canonical.id),
             Keyword.fetch!(opts, :operation_ref)
           ),
         {:ok, :pass} <-
           mark_comment_items_deleted(comment_ids, Keyword.fetch!(opts, :operation_ref)),
         {:ok, _event} <-
           activity(canonical, :permanently_deleted, actor, item.trash_action,
             source: activity_source(opts),
             operation_ref: Keyword.fetch!(opts, :operation_ref)
           ),
         {:ok, _mention_endpoints} <-
           CMS.ArtimentMentions.mark_deleted(%{
             type: canonical.thread,
             article_id: canonical.id
           }),
         {:ok, :pass} <-
           CMS.Articles.RetainedHistory.ensure_unprotected(canonical, item.community_id),
         {:ok, :registered} <-
           CMS.SearchArtiments.Indexer.register_permanent_deletion(
             canonical,
             Keyword.fetch!(opts, :operation_ref)
           ),
         {:ok, _references} <- CMS.Articles.PermanentArticle.prepare_delete(canonical),
         {:ok, _history} <-
           CMS.Articles.RetainedHistory.remove_workspace(canonical, item.community_id),
         {:ok, _versions} <-
           CMS.Articles.PermanentVersions.purge_in_transaction(canonical, item.community_id),
         {:ok, _deleted_article} <- Repo.delete(canonical),
         {:ok, _} <- delete_empty_action(action_id) do
      {:ok, %{done: true, article_id: canonical.id}}
    end
  end

  defp unlink_ticket_sources_before_delete(
         %Article{} = article,
         %Community{} = community,
         actor,
         command_id
       ) do
    CMS.Tickets.Persist.unlink_sources_for_article_in_transaction(
      community,
      article.id,
      actor,
      command_id
    )
  end

  defp unlink_ticket_sources_before_delete(%Article{}, _community, _actor, _command_id) do
    {:error, ArticleErrorCat.article_not_found()}
  end

  defp mark_comment_items_deleted(comment_ids, operation_ref) do
    Enum.reduce_while(comment_ids, {:ok, :pass}, fn comment_id, {:ok, :pass} ->
      case GroupherServer.AlertWall.mark_target_deleted_in_transaction(
             :comment,
             to_string(comment_id),
             operation_ref
           ) do
        {:ok, :pass} -> {:cont, {:ok, :pass}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  @doc "Gets a Trash membership by its opaque Trash hash id."
  @spec get(Ecto.UUID.t()) :: {:ok, TrashedArticle.t()} | {:error, term()}
  def get(hash_id) do
    case Repo.get_by(TrashedArticle, hash_id: hash_id) do
      %TrashedArticle{} = item ->
        {:ok, item |> Repo.preload([:article, :trash_action]) |> hydrate_item()}

      nil ->
        {:error, CMS.Articles.ErrorCat.not_exist("TrashedArticle")}
    end
  end

  @doc "Gets one Trash membership and verifies its public Community/thread scope."
  @spec in_scope(Ecto.UUID.t(), pos_integer(), atom(), term()) ::
          {:ok, TrashedArticle.t()} | {:error, term()}
  def in_scope(hash_id, community_id, thread, actor)
      when is_integer(community_id) and is_atom(thread) do
    with {:ok, hash_id} <- Ecto.UUID.cast(hash_id),
         {:ok, scope} <- GroupherServer.Passport.global_scope(actor),
         %TrashedArticle{} <-
           Repo.one(
             owned_query(TrashedArticle, actor, scope)
             |> where(
               [item],
               item.hash_id == ^hash_id and item.community_id == ^community_id and
                 item.thread == ^thread
             )
           ),
         {:ok, item} <- get(hash_id) do
      {:ok, item}
    else
      _ -> {:error, CMS.Articles.ErrorCat.not_exist("TrashedArticle")}
    end
  end

  @doc "Loads a scoped Trash record for a Command that performs its own Gate admission."
  def load_in_scope(hash_id, community_id, thread) do
    with {:ok, item} <- get(hash_id),
         true <- item.community_id == community_id and item.thread == thread do
      {:ok, item}
    else
      _ -> {:error, CMS.Articles.ErrorCat.not_exist("TrashedArticle")}
    end
  end

  @doc "Lists ordinary stable Article Trash memberships for one Community."
  @spec list(Community.t(), map(), Params.t() | nil, term()) :: {:ok, map()}
  def list(%Community{} = community, filter, pagi, actor) do
    with {:ok, scope} <- GroupherServer.Passport.global_scope(actor) do
      list_owned(community, filter, pagi, actor, scope)
    end
  end

  defp list_owned(community, filter, pagi, actor, scope) do
    query =
      TrashedArticle
      |> owned_query(actor, scope)
      |> join(:inner, [item], article in Article, on: article.id == item.article_id)
      |> join(:inner, [_item, article], community in Community, on: community.id == ^community.id)
      |> join(:left, [item, _article, _community], public in ArticlePublic,
        on: public.article_id == item.article_id
      )
      |> join(:left, [item], binding in ArticleBinding,
        on: binding.article_id == item.article_id and binding.community_id == item.community_id
      )
      |> join(:inner, [item], action in TrashAction, on: action.id == item.trash_action_id)
      |> where([item], item.community_id == ^community.id)
      |> select(
        [item, article, community, public, binding, action],
        {item, article, community, public, binding.inner_id, action}
      )

    query =
      case Map.get(filter, :thread) do
        nil -> query
        thread -> where(query, [item], item.thread == ^thread)
      end

    with {:ok, paged} <-
           ORM.pagi(
             query,
             pagi,
             for: TrashedArticle,
             surface: "articles.trash",
             query_fingerprint:
               :erlang.term_to_binary(
                 {community.id, Map.get(filter, :thread), scope.actor_id, scope.global.is_root}
               )
               |> Base.encode64(),
             cursor_value_func: fn row, fields -> row |> elem(0) |> Map.take(fields) end,
             order: %Order{
               fields: [:deleted_at, :id],
               directions: [:desc, :desc],
               cursor_fields: [:deleted_at, :id]
             }
           ) do
      {:ok,
       paged
       |> Map.update!(:entries, &hydrate_page_items/1)}
    end
  end

  defp owned_query(query, _actor, %{global: %{is_root: true}}), do: query

  defp owned_query(query, %{id: user_id}, %{actor_id: user_id}) do
    owned =
      from(article in Article,
        join: author in Author,
        on: author.id == article.author_id,
        where: author.user_id == ^user_id,
        select: article.id
      )

    from(item in query, where: item.article_id in subquery(owned))
  end

  defp hydrate_page_items(entries) do
    snapshots =
      entries
      |> Enum.map(&elem(&1, 1))
      |> Enum.group_by(& &1.thread)
      |> Enum.reduce(%{}, fn {thread, articles}, acc ->
        Map.merge(acc, CMS.ArticleStats.for_articles(thread, articles))
      end)

    Enum.map(entries, fn {item, article, community, public, inner_id, action} ->
      stats = snapshots[{article.thread, article.id}]

      projection =
        article
        |> Map.from_struct()
        |> Map.put(:title, public && public.title)
        |> Map.put(:inner_id, inner_id)
        |> Map.put(:article_stats, stats)

      item
      |> Map.put(:article, projection)
      |> Map.put(:community, community)
      |> Map.put(:trash_action, action)
    end)
  end

  defp hydrate_item(%TrashedArticle{article: %Article{} = article} = item) do
    public = Repo.get(ArticlePublic, article.id)
    stats = CMS.ArticleStats.for_articles(article.thread, [article])[{article.thread, article.id}]
    community = Repo.get!(Community, item.community_id)

    inner_id =
      case Bindings.get(%{article_id: article.id}, community) do
        {:ok, %{inner_id: inner_id}} -> inner_id
        _ -> nil
      end

    projection =
      article
      |> Map.from_struct()
      |> Map.put(:title, public && public.title)
      |> Map.put(:inner_id, inner_id)
      |> Map.put(:article_stats, stats)

    %{item | article: projection}
  end

  defp create_trash_membership(
         %{community: %Community{} = community} = canonical,
         actor,
         opts
       ) do
    article = struct(Article, Map.from_struct(canonical))

    with {:ok, opts} <- validate_operation_ref_opts(opts),
         {:ok, %{community: %Community{}}} <- Bindings.get(article, community),
         {:ok, lifecycle} <- Lifecycle.lock(article),
         {:ok, action} <-
           create_action(community, actor, %{
             root_type: :article,
             root_ref: article.id,
             retention_days: Keyword.get(opts, :retention_days, @default_retention_days)
           }),
         {:ok, _} <- update_tag_stats(article, -1),
         {:ok, item} <-
           create_membership(action, article, community, lifecycle.state, actor),
         {:ok, _lifecycle} <- Lifecycle.transition(lifecycle, :deleted),
         {:ok, _held_tickets} <-
           reconcile_linked_tickets(
             article,
             community,
             actor,
             Keyword.fetch!(opts, :operation_ref),
             :post_trash
           ),
         {:ok, _} <- update_community_count(article, community),
         {:ok, _event} <- activity(canonical, :trashed, actor, action, opts) do
      _ = CMS.SearchArtiments.Indexer.enqueue_delete(article)
      {:ok, item}
    else
      nil -> {:error, CMS.Articles.ErrorCat.article_not_found("article not found")}
      {:error, reason} -> {:error, reason}
    end
  end

  defp reconcile_linked_tickets(
         %Article{id: post_id},
         _community,
         actor,
         command_id,
         visibility_cause
       )
       when is_binary(command_id) do
    CMS.Tickets.SourceVisibility.update_all_in_transaction(
      post_id,
      actor,
      visibility_cause,
      command_id
    )
  end

  defp reconcile_linked_tickets(
         _article,
         _community,
         _actor,
         _command_id,
         _source_type
       ) do
    {:ok, :pass}
  end

  defp validate_operation_ref_opts(opts) when is_list(opts) do
    case Keyword.fetch(opts, :operation_ref) do
      {:ok, operation_ref} ->
        case Ecto.UUID.cast(operation_ref) do
          {:ok, canonical} -> {:ok, Keyword.put(opts, :operation_ref, canonical)}
          :error -> {:error, Activity.error_cat_invalid_operation_ref()}
        end

      :error ->
        {:error, :operation_ref_required}
    end
  end

  defp validate_operation_ref_opts(_opts), do: {:error, :operation_ref_required}

  defp create_membership(action, article, community, restore_state, actor) do
    with {:ok, %{community: community}} <- Bindings.get(article, community) do
      %TrashedArticle{}
      |> TrashedArticle.changeset(%{
        trash_action_id: action.id,
        community_id: community.id,
        thread: article.thread,
        article_id: article.id,
        restore_state: restore_state,
        deleted_by_id: actor_id(actor),
        deleted_at: action.deleted_at
      })
      |> Repo.insert()
    end
  end

  defp update_tag_stats(article, delta) when delta in [-1, 1] do
    tags =
      CommunityTag
      |> join(:inner, [tag], assignment in ArticleBindingTag, on: assignment.tag_id == tag.id)
      |> join(:inner, [_tag, assignment], binding in ArticleBinding,
        on: binding.id == assignment.article_binding_id
      )
      |> where([_tag, _assignment, binding], binding.article_id == ^article.id)
      |> Repo.all()

    case Stats.update_many(article, Enum.map(tags, &{&1, delta})) do
      {:ok, _result} -> {:ok, :pass}
      {:error, _reason} = error -> error
    end
  end

  defp update_community_count(article, %Community{} = community) do
    with {:ok, %{community: %Community{}}} <- Bindings.get(article, community),
         {:ok, _community} <- CMS.Communities.update_count_field(community, article.thread) do
      {:ok, :pass}
    else
      nil -> {:error, CMS.Articles.ErrorCat.article_not_found("community not found")}
      {:error, _reason} = error -> error
    end
  end

  defp explicit_community(opts) do
    case Keyword.get(opts, :community) do
      %Community{} = community ->
        {:ok, community}

      _ ->
        case Keyword.get(opts, :community_id) do
          community_id when is_integer(community_id) ->
            case Repo.get(Community, community_id) do
              %Community{} = community -> {:ok, community}
              nil -> {:error, ArticleErrorCat.binding_not_found()}
            end

          _ ->
            {:error, ArticleErrorCat.binding_context_required()}
        end
    end
  end

  defp resolve_item(%TrashedArticle{} = item), do: {:ok, Repo.preload(item, :trash_action)}
  defp resolve_item(hash_id), do: get(hash_id)

  defp activity(article, action, actor, %TrashAction{}, opts) do
    payload =
      if action in [:trashed, :restored] do
        %{operation_scope: "article", effect: "effective"}
      else
        %{}
      end

    Effects.activity(article, action,
      actor: activity_actor(actor),
      payload: payload,
      source: Keyword.get(opts, :source, :api),
      operation_ref: Keyword.fetch!(opts, :operation_ref),
      occurred_at: DateTime.utc_now(:second)
    )
  end

  defp activity_source(opts) do
    Activity.const_normalize_source(Keyword.get(opts, :source, :api))
  end

  defp activity_actor(nil), do: :system
  defp activity_actor(:operations), do: :system
  defp activity_actor(actor), do: actor

  defp actor_id(%{id: id}) when is_integer(id), do: id
  defp actor_id(_actor), do: nil
  defp normalize_delete({:ok, _row}), do: {:ok, :pass}
  defp normalize_delete({:error, reason}), do: {:error, reason}
end
