defmodule GroupherServer.CMS.Tickets.Persist do
  @moduledoc """
  Persists Ticket changes within an authorized Command transaction.

  Stable Article identity, TicketState and its Activity are changed in one receipt
  transaction. Public User Tickets share the existing Community numbering
  counter; Worker and Case identities stay internal.

      Ticket intent + actor
        -> authorized caller-owned transaction
        -> transactional Article/Ticket facts, Activity and Outbox effects
  """

  import Ecto.Query

  alias GroupherServer.CMS

  alias GroupherServer.{Accounts, Activity, CMS, Repo}
  alias CMS.Artiment.BodyBag
  alias Accounts.Model.User
  alias CMS.Articles.{BindingInstances, Numbering, Persist}

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticleSnapshot,
    ArticleWorkingCopy,
    ArticleLifecycle,
    ArticleReviewBlock,
    Author,
    Community,
    CommunityAdmin,
    CommunityTag,
    TicketCaseMember,
    TicketCaseWorker,
    TicketAssignee,
    TicketFacet,
    TicketState,
    TicketTag,
    TicketUpdate,
    TicketWorker
  }

  alias CMS.Tickets.{ErrorCat, Lifecycle, Model.Source, Notifications, VisibleSources}
  alias Activity.Model.TicketLog

  @doc "按当前来源可见性更新该卡的发布资格与缓存。"
  def refresh_source_visibility(community, link, _actor, :source_publication, operation_ref) do
    with {:ok, state, _article, binding} <- lock_state(community, link.ticket_id),
         {:ok, state} <- Lifecycle.increment_version(state),
         {:ok, _} <- CMS.Tickets.NoticeFact.recheck(state.article_id, operation_ref),
         {:ok, _} <- invalidate_user_ticket_cache(community, state, binding, operation_ref) do
      {:ok, :pass}
    end
  end

  def refresh_source_visibility(community, link, actor, cause, operation_ref) do
    with {:ok, state, article, binding} <- lock_state(community, link.ticket_id),
         {:ok, lifecycle} <- lock_ticket_lifecycle(article),
         {:ok, state} <- Lifecycle.increment_version(state),
         {:ok, _} <-
           withdraw_if_sole_source_hidden(
             community,
             article,
             lifecycle,
             link,
             actor,
             CMS.Tickets.Const.cause_value(cause),
             operation_ref
           ),
         {:ok, _} <- CMS.Tickets.NoticeFact.recheck(state.article_id, operation_ref),
         {:ok, _} <- invalidate_user_ticket_cache(community, state, binding, operation_ref) do
      {:ok, :pass}
    end
  end

  @doc "文章永久删除前，解除它和其下评论在所有社区的 Ticket 关联。"
  def unlink_sources_for_article_in_transaction(%Community{} = community, article_id, actor, ref) do
    with {:ok, _parent, _binding} <- lock_article_source(community, article_id) do
      unlink_article_sources(Repo.all(linked_sources(article_id)), article_id, actor, ref)
    end
  end

  @doc "永久移除已独占准入的文档绑定时，仅解除同社区的 Ticket 关联。"
  def unlink_sources_for_binding_in_transaction(%Community{} = community, article_id, actor, ref) do
    links =
      from([source_community: owner] in linked_sources(article_id),
        where: owner.id == ^community.id
      )

    case Repo.all(links) do
      [] ->
        {:ok, :pass}

      links ->
        with {:ok, _parent, _binding} <- lock_article_source(community, article_id) do
          unlink_article_sources(links, article_id, actor, ref)
        end
    end
  end

  defp linked_sources(article_id) do
    from(link in Source.for_parent(article_id),
      join: state in TicketState,
      on: state.article_id == link.ticket_id and state.type == :user,
      join: binding in ArticleBinding,
      on: binding.id == state.article_binding_id,
      join: owner in Community,
      as: :source_community,
      on: owner.id == binding.community_id,
      order_by: [asc: link.ticket_id, asc: link.id],
      select: {link, owner}
    )
  end

  defp unlink_article_sources(links, article_id, actor, ref) do
    Enum.reduce_while(links, {:ok, :pass}, fn {link, owner}, {:ok, :pass} ->
      source_binding =
        Repo.get_by!(ArticleBinding, article_id: article_id, community_id: owner.id)

      with {:ok, state, article, binding} <- lock_state(owner, link.ticket_id),
           {:ok, :pass} <-
             unlink_source_in_transaction(
               owner,
               state,
               article,
               binding,
               link,
               source_binding.inner_id,
               actor,
               ref
             ) do
        {:cont, {:ok, :pass}}
      else
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  @doc "Advances the internal lifecycle version and cache after a Ticket ReviewBlock changes."
  def review_block_changed(%Community{} = community, ticket_id, actor, command_id)
      when is_binary(ticket_id) and is_binary(command_id) do
    with {:ok, state, article, binding} <- lock_state(community, ticket_id),
         {:ok, lifecycle} <- lock_ticket_lifecycle(article),
         {:ok, lifecycle} <-
           reconcile_ticket_review_lifecycle(state, article, lifecycle, actor, command_id),
         {:ok, _} <-
           CMS.Tickets.SourceVisibility.update_all_in_transaction(
             ticket_id,
             actor,
             :ticket_source_visibility,
             command_id
           ),
         {:ok, _} <- CMS.Tickets.NoticeFact.recheck(ticket_id, command_id),
         {:ok, _cache} <-
           invalidate_user_ticket_cache(community, state, binding, command_id) do
      {:ok, lifecycle}
    end
  end

  defp unlink_source_in_transaction(
         community,
         state,
         article,
         binding,
         link,
         old_post_inner_id,
         actor,
         command_id
       ) do
    with {:ok, _deleted} <- CMS.Tickets.SourceWriter.delete(link),
         {:ok, updated_state} <- Lifecycle.increment_version(state),
         {:ok, lifecycle} <- lock_ticket_lifecycle(article),
         {:ok, _lifecycle} <-
           reconcile_after_source_change(
             community,
             updated_state,
             article,
             lifecycle,
             actor,
             link,
             command_id
           ),
         {:ok, _activity} <-
           log_ticket_activity(article, :source_unlinked, actor, command_id,
             event_ref: Activity.event_ref_derive({command_id, :ticket_source_unlinked, link.id}),
             metadata: %{
               ticket_source_id: link.id,
               source_type: to_string(link.type),
               source_id: Source.target_id(link)
             }
           ),
         {:ok, _} <- CMS.Tickets.NoticeFact.recheck(state.article_id, command_id),
         {:ok, _cache} <-
           invalidate_user_ticket_cache(
             community,
             updated_state,
             binding,
             command_id,
             post_numbers(link.type, old_post_inner_id)
           ) do
      {:ok, :pass}
    end
  end

  defp reconcile_after_source_change(
         community,
         _state,
         article,
         %ArticleLifecycle{state: :published} = lifecycle,
         actor,
         link,
         command_id
       ) do
    remaining_count =
      Repo.aggregate(
        from(link in Source, where: link.ticket_id == ^article.id),
        :count
      )

    should_move_to_draft? =
      remaining_count == 0 or
        (remaining_count == 1 and not has_visible_source?(community, article.id))

    if should_move_to_draft? do
      with {:ok, author} <- review_author(article, actor),
           {:ok, _draft} <-
             CMS.Tickets.Content.ensure_workspace(article, author,
               expected_lifecycle_version: lifecycle.version
             ),
           {:ok, updated_lifecycle} <- CMS.Articles.Lifecycle.transition(lifecycle, :draft),
           {:ok, _activity} <-
             log_ticket_activity(article, :moved_to_draft, actor, command_id,
               metadata: %{
                 lifecycle_version: updated_lifecycle.version,
                 reason: "ticket_source_unlinked",
                 source_type: to_string(link.type),
                 source_id: Source.target_id(link)
               }
             ),
           {:ok, _} <-
             CMS.Tickets.SourceVisibility.update_all_in_transaction(
               article.id,
               actor,
               :ticket_source_visibility,
               command_id
             ) do
        {:ok, updated_lifecycle}
      end
    else
      {:ok, lifecycle}
    end
  end

  defp reconcile_after_source_change(
         _community,
         _state,
         _article,
         lifecycle,
         _actor,
         _post_id,
         _command_id
       ) do
    {:ok, lifecycle}
  end

  defp withdraw_if_sole_source_hidden(
         community,
         article,
         %ArticleLifecycle{state: :published} = lifecycle,
         link,
         actor,
         cause,
         ref
       ) do
    other_links = from(s in Source, where: s.ticket_id == ^article.id and s.id != ^link.id)

    if Repo.exists?(other_links) or has_visible_source?(community, article.id) do
      {:ok, lifecycle}
    else
      with {:ok, author} <- review_author(article, actor),
           {:ok, _draft} <-
             CMS.Tickets.Content.ensure_workspace(article, author,
               expected_lifecycle_version: lifecycle.version
             ),
           {:ok, updated} <- CMS.Articles.Lifecycle.transition(lifecycle, :draft),
           {:ok, _} <-
             log_ticket_activity(article, :moved_to_draft, actor, ref,
               metadata: %{
                 lifecycle_version: updated.version,
                 reason: hidden_reason(link.type),
                 source_type: to_string(link.type),
                 visibility_cause: cause,
                 source_id: Source.target_id(link)
               }
             ),
           {:ok, _} <-
             CMS.Tickets.SourceVisibility.update_all_in_transaction(
               article.id,
               actor,
               :ticket_source_visibility,
               ref
             ) do
        {:ok, updated}
      end
    end
  end

  defp withdraw_if_sole_source_hidden(_, _, lifecycle, _, _, _, _), do: {:ok, lifecycle}
  defp hidden_reason(:post), do: "linked_post_hidden"
  defp hidden_reason(_), do: "linked_source_hidden"

  defp reconcile_ticket_review_lifecycle(state, article, lifecycle, actor, command_id) do
    active_types =
      from(block in ArticleReviewBlock,
        where: block.article_id == ^article.id and is_nil(block.resolved_at),
        select: block.type
      )
      |> Repo.all()

    target_state =
      if state.type == :user and lifecycle.state == :published and
           Enum.any?(active_types, &(&1 != :ai_review_hold)) do
        :draft
      else
        lifecycle.state
      end

    with {:ok, _draft} <- maybe_ensure_ticket_draft(article, lifecycle, target_state, actor),
         {:ok, updated_lifecycle} <- CMS.Articles.Lifecycle.transition(lifecycle, target_state),
         {:ok, _activity} <-
           maybe_log_ticket_review_downgrade(
             article,
             lifecycle,
             updated_lifecycle,
             target_state,
             actor,
             command_id
           ) do
      {:ok, updated_lifecycle}
    end
  end

  defp maybe_ensure_ticket_draft(article, lifecycle, :draft, actor)
       when lifecycle.state == :published do
    with {:ok, author} <- review_author(article, actor),
         {:ok, draft} <-
           CMS.Tickets.Content.ensure_workspace(article, author,
             expected_lifecycle_version: lifecycle.version
           ) do
      {:ok, draft}
    end
  end

  defp maybe_ensure_ticket_draft(_article, _lifecycle, _target_state, _actor) do
    {:ok, :pass}
  end

  defp maybe_log_ticket_review_downgrade(
         article,
         %ArticleLifecycle{state: :published},
         %ArticleLifecycle{state: :draft} = lifecycle,
         :draft,
         actor,
         operation_ref
       ) do
    log_ticket_activity(article, :moved_to_draft, actor, operation_ref,
      metadata: %{
        lifecycle_version: lifecycle.version,
        reason: "ticket_review_block"
      }
    )
  end

  defp maybe_log_ticket_review_downgrade(
         _article,
         _lifecycle,
         _updated_lifecycle,
         _target_state,
         _actor,
         _operation_ref
       ) do
    {:ok, :pass}
  end

  defp review_author(_article, %User{} = actor), do: Persist.ensure_author_exists(actor)

  defp review_author(%Article{author_id: author_id}, _actor) do
    case Repo.get(Author, author_id) do
      %Author{} = author -> {:ok, author}
      nil -> {:error, ErrorCat.not_found()}
    end
  end

  @doc false
  def create_user(community, post_id, attrs, context) do
    with {:ok, post, _public, snapshot, post_binding} <-
           lock_public_post(community, post_id, context.actor),
         {:ok, body_bag} <- snapshot_body_bag(snapshot),
         {:ok, author} <- Persist.ensure_author_exists(context.actor),
         {:ok, %{article: article, working_copy: working_copy}} <-
           CMS.Tickets.Content.create_workspace(
             community,
             %{
               title: attr_or_source(attrs, :title, snapshot.title),
               digest: attr_or_source(attrs, :digest, snapshot.digest),
               body_bag: body_bag
             },
             author,
             context.operation_ref
           ),
         {:ok, :pass} <-
           CMS.Tickets.Content.clone_snapshot_refs(post, snapshot, article, working_copy),
         {:ok, ticket_binding} <- CMS.Articles.Bindings.fetch_binding(article.id, community.id),
         {:ok, _state} <- insert_state(article, ticket_binding, :user, :todo),
         {:ok, _link} <- insert_post_link(article, post),
         {:ok, _post_activity} <-
           insert_post_ticket_activity(
             post,
             post_binding,
             :ticket_created,
             article,
             ticket_binding,
             context.actor,
             context.operation_ref
           ),
         {:ok, _activity} <-
           insert_created_activity(article, context.actor, context.operation_ref) do
      {:ok, article.id}
    else
      nil -> {:error, ErrorCat.invalid_ticket_content()}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc false
  def create_worker(community, parent_id, attrs, expected_version, context) do
    with {:ok, parent_state, parent, parent_binding} <- lock_state(community, parent_id),
         true <- parent_state.type == :user,
         {:ok, :pass} <- Lifecycle.ensure_version(parent_state, expected_version),
         false <- parent_state.status == :done,
         {:ok, parent_content} <- ticket_content_for_clone(parent),
         {:ok, author} <- Persist.ensure_author_exists(context.actor),
         {:ok, %{article: article, working_copy: working_copy}} <-
           CMS.Tickets.Content.create_workspace(
             community,
             parent_content
             |> Map.take([:title, :digest, :body_bag])
             |> Map.merge(Map.take(attrs, [:title, :digest])),
             author,
             context.operation_ref
           ),
         {:ok, :pass} <-
           clone_parent_ticket_refs(parent, parent_content, article, working_copy),
         {:ok, binding} <- CMS.Articles.Bindings.fetch_binding(article.id, community.id),
         {:ok, _state} <- insert_state(article, binding, :worker, :todo),
         {:ok, _relation} <- insert_worker(parent.id, article.id),
         {:ok, _activity} <-
           insert_created_activity(article, context.actor, context.operation_ref),
         {:ok, parent_state} <- Lifecycle.increment_version(parent_state),
         {:ok, _cache} <-
           invalidate_user_ticket_cache(
             community,
             parent_state,
             parent_binding,
             context.operation_ref
           ) do
      {:ok, article.id}
    else
      true -> {:error, ErrorCat.parent_ticket_done()}
      false -> {:error, ErrorCat.invalid_ticket_type()}
      error -> error
    end
  end

  @doc false
  def create_case(community, attrs, context) do
    with {:ok, title} <- required_title(attrs),
         {:ok, author} <- Persist.ensure_author_exists(context.actor),
         {:ok, body_bag} <- ticket_body_bag(attrs),
         {:ok, %{article: article}} <-
           CMS.Tickets.Content.create_workspace(
             community,
             %{
               title: title,
               digest: Map.get(attrs, :digest) || Map.get(attrs, "digest") || "",
               body_bag: body_bag
             },
             author,
             context.operation_ref
           ),
         {:ok, binding} <- CMS.Articles.Bindings.fetch_binding(article.id, community.id),
         {:ok, _state} <- insert_state(article, binding, :case, :open),
         {:ok, _activity} <-
           insert_created_activity(article, context.actor, context.operation_ref) do
      case value(attrs, :member_ticket_id) do
        nil ->
          {:ok, article.id}

        ticket_id when is_binary(ticket_id) ->
          with {:ok, member_ticket, _member_revision} <- lock_ticket(community, ticket_id, :user),
               {:ok, _member, _changed?} <- insert_case_member(article.id, member_ticket.id) do
            {:ok, article.id}
          end

        _ ->
          {:error, ErrorCat.invalid_ticket_type()}
      end
    end
  end

  @doc false
  def add_case_member(community, case_id, ticket_id, expected_version, _context) do
    with {:ok, case_state, _case_article, _case_binding} <- lock_state(community, case_id),
         true <- case_state.type == :case,
         {:ok, :pass} <- Lifecycle.ensure_version(case_state, expected_version),
         {:ok, user_ticket, _revision} <- lock_ticket(community, ticket_id, :user),
         {:ok, _member, changed?} <- insert_case_member(case_id, user_ticket.id),
         {:ok, _case_state} <- maybe_increment_version(case_state, changed?) do
      {:ok, case_id}
    else
      false -> {:error, ErrorCat.invalid_ticket_type()}
      error -> error
    end
  end

  @doc false
  def remove_case_member(community, case_id, ticket_id, expected_version, _context) do
    with {:ok, case_state, _case_article, _case_binding} <- lock_state(community, case_id),
         true <- case_state.type == :case,
         {:ok, :pass} <- Lifecycle.ensure_version(case_state, expected_version),
         {:ok, member_ticket, _revision} <- lock_ticket(community, ticket_id, :user) do
      case Repo.get_by(TicketCaseMember,
             case_ticket_id: case_id,
             user_ticket_id: member_ticket.id
           ) do
        nil ->
          {:ok, case_id}

        %TicketCaseMember{} = member ->
          with {:ok, _deleted} <- Repo.delete(member),
               {:ok, _deleted_count} <- delete_case_worker_refs(case_id, member_ticket.id),
               {:ok, _case_state} <- Lifecycle.increment_version(case_state) do
            {:ok, case_id}
          end
      end
    else
      false -> {:error, ErrorCat.invalid_ticket_type()}
      error -> error
    end
  end

  @doc false
  def add_case_worker(community, case_id, worker_id, expected_version, _context) do
    with {:ok, case_state, _case_article, _case_binding} <- lock_state(community, case_id),
         true <- case_state.type == :case,
         {:ok, :pass} <- Lifecycle.ensure_version(case_state, expected_version),
         {:ok, worker_article, _revision} <- lock_ticket(community, worker_id, :worker),
         true <- case_worker_is_member_owned?(case_id, worker_id),
         {:ok, _relation, changed?} <- insert_case_worker(case_id, worker_article.id),
         {:ok, _case_state} <- maybe_increment_version(case_state, changed?) do
      {:ok, case_id}
    else
      false -> {:error, ErrorCat.invalid_ticket_type()}
      error -> error
    end
  end

  @doc false
  def set_assignees(community, ticket_id, user_logins, expected_version, _context) do
    with {:ok, state, _article, _binding} <- lock_state(community, ticket_id),
         {:ok, :pass} <- Lifecycle.ensure_version(state, expected_version),
         {:ok, changed?} <- replace_assignees(state.article_id, community.id, user_logins),
         {:ok, _state} <- maybe_increment_version(state, changed?) do
      {:ok, ticket_id}
    end
  end

  @doc false
  def set_tags(community, ticket_id, tag_ids, expected_version, _context) do
    with {:ok, state, _article, _binding} <- lock_state(community, ticket_id),
         {:ok, :pass} <- Lifecycle.ensure_version(state, expected_version),
         {:ok, changed?} <- replace_tags(state.article_id, community.id, tag_ids),
         {:ok, _state} <- maybe_increment_version(state, changed?) do
      {:ok, ticket_id}
    end
  end

  @doc false
  def set_facets(community, ticket_id, facets, expected_version, _context) do
    with {:ok, state, _article, _binding} <- lock_state(community, ticket_id),
         {:ok, :pass} <- Lifecycle.ensure_version(state, expected_version),
         {:ok, changed?} <- replace_facets(state.article_id, facets),
         {:ok, _state} <- maybe_increment_version(state, changed?) do
      {:ok, ticket_id}
    end
  end

  @doc false
  def transition(community, ticket_id, status, expected_version, context) do
    with {:ok, state, _article, binding} <- lock_state(community, ticket_id),
         {:ok, :pass} <- Lifecycle.ensure_version(state, expected_version),
         {:ok, :pass} <- Lifecycle.validate_transition(state, status),
         from_status = state.status,
         {:ok, state} <- Lifecycle.update_status(state, status),
         {:ok, activity} <-
           insert_status_event(
             ticket_id,
             from_status,
             state.status,
             context.actor,
             context.operation_ref
           ),
         {:ok, _notification} <-
           Notifications.enqueue_activity(
             community,
             state,
             activity,
             context.actor,
             context.operation_ref
           ),
         {:ok, _cache} <-
           invalidate_user_ticket_cache(
             community,
             state,
             binding,
             context.operation_ref
           ) do
      {:ok, ticket_id}
    end
  end

  @doc false
  def move(community, ticket_id, status, rank, expected_version, context) do
    with {:ok, state, _article, binding} <- lock_state(community, ticket_id),
         {:ok, :pass} <- Lifecycle.ensure_version(state, expected_version),
         true <- is_integer(rank) and rank >= 0,
         target_status = status || state.status,
         {:ok, :pass} <- Lifecycle.validate_same_or_transition(state, target_status),
         from_status = state.status,
         {:ok, state} <- Lifecycle.update_position(state, target_status, rank),
         {:ok, activity} <- maybe_insert_status_event(ticket_id, from_status, state, context),
         {:ok, _notification} <- enqueue_status_event(community, state, activity, context),
         {:ok, _cache} <-
           invalidate_user_ticket_cache(
             community,
             state,
             binding,
             context.operation_ref
           ) do
      {:ok, ticket_id}
    else
      false -> {:error, ErrorCat.invalid_ticket_content()}
      error -> error
    end
  end

  @doc false
  def set_dependency(community, ticket_id, attrs, expected_version, context) do
    # The command Gate already holds FOR UPDATE on this community until receipt commit.
    with {:ok, _} <- Ecto.UUID.cast(ticket_id),
         {:ok, _} <- Ecto.UUID.cast(attrs.predecessor_id),
         {:ok, _pred, _article, _binding} <- lock_state(community, attrs.predecessor_id),
         {:ok, state, _article, binding} <- lock_state(community, ticket_id),
         {:ok, :pass} <- Lifecycle.ensure_version(state, expected_version),
         {:ok, changed?} <- CMS.Tickets.Dependencies.change(community, ticket_id, attrs),
         {:ok, state} <- maybe_increment_version(state, changed?),
         {:ok, _} <-
           invalidate_user_ticket_cache(community, state, binding, context.operation_ref) do
      {:ok, ticket_id}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, ErrorCat.not_found()}
    end
  end

  @doc false
  def update(community, ticket_id, attrs, expected_version, context) do
    with {:ok, state, _article, binding} <- lock_state(community, ticket_id),
         {:ok, :pass} <- Lifecycle.ensure_version(state, expected_version),
         {:ok, state} <- update_ticket_fields(state, attrs),
         {:ok, _cache} <-
           invalidate_user_ticket_cache(
             community,
             state,
             binding,
             context.operation_ref
           ) do
      {:ok, ticket_id}
    else
      nil -> {:error, ErrorCat.not_found()}
      {:error, _reason} = error -> error
      _ -> {:error, ErrorCat.invalid_ticket_content()}
    end
  end

  @doc false
  def ensure_draft(community, ticket_id, expected_lifecycle_version, context) do
    with {:ok, state, article, _binding} <- lock_state(community, ticket_id),
         true <- state.type == :user,
         {:ok, lifecycle} <- lock_ticket_lifecycle(article),
         true <- lifecycle.version == expected_lifecycle_version,
         {:ok, author} <- Persist.ensure_author_exists(context.actor),
         {:ok, _draft} <-
           CMS.Tickets.Content.ensure_workspace(article, author,
             expected_lifecycle_version: expected_lifecycle_version
           ) do
      {:ok, ticket_id}
    else
      false -> {:error, ErrorCat.version_conflict()}
      error -> error
    end
  end

  @doc false
  def save_draft(
        community,
        ticket_id,
        attrs,
        expected_revision,
        expected_lifecycle_version,
        context
      ) do
    with {:ok, _state, article, _binding} <- lock_state(community, ticket_id),
         {:ok, lifecycle} <- lock_ticket_lifecycle(article),
         true <- lifecycle.version == expected_lifecycle_version,
         {:ok, draft} <- CMS.Tickets.Content.workspace(article),
         true <- draft.revision == expected_revision,
         {:ok, author} <- Persist.ensure_author_exists(context.actor),
         {:ok, changed_attrs} <- changed_content_attrs(article, draft, attrs),
         {:ok, _saved_draft} <-
           maybe_save_ticket_draft(article, changed_attrs, author, lifecycle, draft) do
      {:ok, ticket_id}
    else
      false -> {:error, ErrorCat.version_conflict()}
      error -> error
    end
  end

  @doc false
  def publish(
        community,
        ticket_id,
        reason,
        expected_revision,
        expected_lifecycle_version,
        expected_workflow_version,
        expected_preview,
        context
      ) do
    with {:ok, :pass} <- lock_ticket_sources(ticket_id),
         {:ok, state, article, binding} <- lock_state(community, ticket_id),
         true <- state.type == :user,
         {:ok, :pass} <- Lifecycle.ensure_version(state, expected_workflow_version),
         {:ok, [_]} <- BindingInstances.resolve_active_scopes_in_transaction([binding]),
         {:ok, lifecycle} <- lock_ticket_lifecycle(article),
         true <- lifecycle.version == expected_lifecycle_version,
         {:ok, draft} <- CMS.Tickets.Content.workspace(article),
         true <- draft.revision == expected_revision,
         true <- public_ticket_publish_allowed?(community, ticket_id),
         true <-
           expected_preview == CMS.Tickets.Publication.preview_anchor(community, ticket_id),
         {:ok, result} <-
           record_visibility_change(
             community,
             state,
             article,
             binding,
             :published,
             reason,
             context
           ) do
      {:ok, result}
    else
      false -> {:error, ErrorCat.version_conflict()}
      error -> error
    end
  end

  @doc false
  def move_to_draft(community, ticket_id, reason, expected_lifecycle_version, context) do
    with {:ok, state, article, binding} <- lock_state(community, ticket_id),
         true <- state.type == :user,
         {:ok, lifecycle} <- lock_ticket_lifecycle(article),
         true <- lifecycle.version == expected_lifecycle_version do
      case lifecycle.state do
        :draft ->
          {:ok, ticket_id}

        :published ->
          record_visibility_change(
            community,
            state,
            article,
            binding,
            :draft,
            reason,
            context
          )

        _ ->
          {:error, ErrorCat.invalid_visibility_transition()}
      end
    else
      false -> {:error, ErrorCat.version_conflict()}
      error -> error
    end
  end

  @doc false
  def add_update(
        community,
        ticket_id,
        body,
        visibility,
        supersedes_id,
        expected_lifecycle_version,
        expected_version,
        context
      ) do
    with {:ok, state, article, binding} <- lock_state(community, ticket_id),
         {:ok, :pass} <- Lifecycle.ensure_version(state, expected_version),
         {:ok, visibility} <- update_visibility_value(visibility, state),
         {:ok, :pass} <- ensure_update_lifecycle(visibility, article, expected_lifecycle_version),
         {:ok, supersedes_id} <- validate_supersedes(ticket_id, visibility, supersedes_id),
         {:ok, update} <-
           insert_update(ticket_id, body, visibility, supersedes_id, context.actor),
         {:ok, _activity} <- insert_update_activity(article, update, context),
         {:ok, state} <- Lifecycle.increment_version(state),
         {:ok, _} <-
           if(supersedes_id,
             do: CMS.Tickets.NoticeFact.recheck(ticket_id, context.operation_ref),
             else: {:ok, :pass}
           ),
         {:ok, _notification} <-
           Notifications.enqueue_update(
             community,
             state,
             update,
             context.actor,
             context.operation_ref
           ),
         {:ok, _cache} <-
           (if visibility == :public do
              invalidate_user_ticket_cache(
                community,
                state,
                binding,
                context.operation_ref
              )
            else
              {:ok, :pass}
            end) do
      {:ok, ticket_id}
    end
  end

  @doc false
  def link_source(community, ticket_id, type, id, expected_version, context) do
    target = Source.target_attrs(type, id)

    with {:ok, parent, source_binding} <- lock_target(community, type, id),
         {:ok, state, ticket, binding} <- lock_state(community, ticket_id),
         {:ok, :pass} <- ensure_linkable(state),
         {:ok, :pass} <- Lifecycle.ensure_version(state, expected_version) do
      attrs = Map.put(target, :ticket_id, ticket_id)

      case Repo.get_by(Source, Map.to_list(attrs)) do
        %Source{} = link ->
          with {:ok, :pass} <- ensure_source_visible(community, link.id), do: {:ok, ticket_id}

        nil ->
          with {:ok, link} <- insert_link(attrs),
               {:ok, :pass} <- ensure_source_visible(community, link.id),
               {:ok, state} <- Lifecycle.increment_version(state),
               {:ok, _} <- log_source_link(type, parent, source_binding, ticket, binding, context),
               {:ok, _} <-
                 log_ticket_activity(ticket, :source_linked, context.actor, context.operation_ref,
                   metadata: %{
                     ticket_source_id: link.id,
                     source_type: to_string(type),
                     source_id: id
                   }
                 ),
               {:ok, _} <-
                 invalidate_user_ticket_cache(
                   community,
                   state,
                   binding,
                   context.operation_ref,
                   post_numbers(type, source_binding.inner_id)
                 ) do
            {:ok, ticket_id}
          end
      end
    end
  end

  defp ensure_source_visible(community, link_id) do
    if Repo.exists?(
         from(s in subquery(VisibleSources.links(community)), where: s.source_id == ^link_id)
       ) do
      {:ok, :pass}
    else
      {:error, ErrorCat.post_not_public()}
    end
  end

  defp log_source_link(:post, post, source_binding, ticket, binding, context) do
    insert_post_ticket_activity(
      post,
      source_binding,
      :ticket_linked,
      ticket,
      binding,
      context.actor,
      context.operation_ref
    )
  end

  defp log_source_link(_type, _parent, _source_binding, _ticket, _binding, _context) do
    {:ok, :pass}
  end

  defp post_numbers(:post, number) when is_integer(number), do: [number]
  defp post_numbers(_, _), do: []

  @doc false
  def unlink_source(community, ticket_id, source_id, expected_version, context) do
    case Repo.get_by(Source, id: source_id, ticket_id: ticket_id) do
      nil ->
        with {:ok, state, _article, _binding} <- lock_state(community, ticket_id),
             true <- state.type == :user,
             {:ok, :pass} <- Lifecycle.ensure_version(state, expected_version) do
          {:ok, ticket_id}
        else
          false -> {:error, ErrorCat.invalid_ticket_type()}
          error -> error
        end

      %Source{} = source ->
        with {:ok, _parent, post_binding} <-
               lock_target(community, source.type, Source.target_id(source)),
             {:ok, state, article, binding} <- lock_state(community, ticket_id),
             true <- state.type == :user,
             {:ok, :pass} <- Lifecycle.ensure_version(state, expected_version),
             %Source{} = link <- lock_source(source.id, ticket_id) do
          with {:ok, :pass} <-
                 unlink_source_in_transaction(
                   community,
                   state,
                   article,
                   binding,
                   link,
                   post_binding.inner_id,
                   context.actor,
                   context.operation_ref
                 ) do
            {:ok, ticket_id}
          end
        else
          false -> {:error, ErrorCat.invalid_ticket_type()}
          nil -> {:error, ErrorCat.not_found()}
          error -> error
        end
    end
  end

  defp record_visibility_change(
         community,
         state,
         article,
         binding,
         target_lifecycle_state,
         reason,
         context
       ) do
    with {:ok, lifecycle} <- lock_ticket_lifecycle(article),
         {:ok, lifecycle, snapshot} <-
           prepare_visibility_content(
             article,
             lifecycle,
             target_lifecycle_state,
             context.actor,
             context.operation_ref
           ),
         {:ok, updated_lifecycle} <-
           CMS.Articles.Lifecycle.transition(lifecycle, target_lifecycle_state),
         {:ok, updated_state} <- Lifecycle.increment_version(state),
         {:ok, updated_binding} <- ensure_ticket_number(binding, target_lifecycle_state),
         {:ok, _public} <-
           maybe_select_ticket_public(
             article,
             updated_binding,
             snapshot,
             target_lifecycle_state,
             context
           ),
         {:ok, activity} <-
           log_ticket_activity(
             article,
             if(target_lifecycle_state == :published, do: :published, else: :moved_to_draft),
             context.actor,
             context.operation_ref,
             metadata: %{
               lifecycle_version: updated_lifecycle.version,
               reason: reason,
               from_publication_state: Atom.to_string(lifecycle.state),
               to_publication_state: Atom.to_string(target_lifecycle_state)
             },
             payload: visibility_payload(snapshot)
           ),
         {:ok, _notification} <-
           (if target_lifecycle_state == :published do
              Notifications.enqueue_activity(
                community,
                updated_state,
                activity,
                context.actor,
                context.operation_ref
              )
            else
              CMS.Tickets.NoticeFact.recheck(state.article_id, context.operation_ref)
            end),
         {:ok, _cache} <-
           invalidate_user_ticket_cache(
             community,
             updated_state,
             updated_binding,
             context.operation_ref
           ),
         {:ok, _} <-
           CMS.Tickets.SourceVisibility.update_all_in_transaction(
             article.id,
             context.actor,
             :ticket_source_visibility,
             context.operation_ref
           ) do
      {:ok, article.id}
    else
      nil -> {:error, ErrorCat.not_found()}
      {:error, _reason} = error -> error
    end
  end

  defp prepare_visibility_content(
         article,
         %ArticleLifecycle{state: :published} = lifecycle,
         :draft,
         actor,
         _command_id
       ) do
    with {:ok, author} <- Persist.ensure_author_exists(actor),
         {:ok, _draft} <-
           CMS.Tickets.Content.ensure_workspace(article, author,
             expected_lifecycle_version: lifecycle.version
           ) do
      {:ok, lifecycle, nil}
    end
  end

  defp prepare_visibility_content(
         _article,
         %ArticleLifecycle{state: :draft} = lifecycle,
         :draft,
         _actor,
         _command_id
       ) do
    {:ok, lifecycle, nil}
  end

  defp prepare_visibility_content(
         article,
         %ArticleLifecycle{state: :draft} = lifecycle,
         :published,
         actor,
         command_id
       ) do
    with {:ok, working_copy} <- CMS.Tickets.Content.workspace(article),
         {:ok, snapshot} <-
           CMS.Tickets.Content.freeze_working_copy(
             article,
             working_copy,
             actor,
             command_id
           ) do
      {:ok, lifecycle, {snapshot, working_copy}}
    end
  end

  defp prepare_visibility_content(
         article,
         %ArticleLifecycle{state: :published} = lifecycle,
         :published,
         actor,
         command_id
       ) do
    with {:ok, working_copy} <- CMS.Tickets.Content.workspace(article),
         {:ok, snapshot} <-
           CMS.Tickets.Content.freeze_working_copy(
             article,
             working_copy,
             actor,
             command_id
           ) do
      {:ok, lifecycle, {snapshot, working_copy}}
    end
  end

  defp prepare_visibility_content(_article, _lifecycle, _target, _actor, _command_id) do
    {:error, ErrorCat.invalid_visibility_transition()}
  end

  defp maybe_select_ticket_public(_article, _binding, nil, :draft, _context), do: {:ok, :pass}

  defp maybe_select_ticket_public(
         article,
         binding,
         {%ArticleSnapshot{} = snapshot, %ArticleWorkingCopy{} = working_copy},
         :published,
         context
       ) do
    snapshot = Repo.preload(snapshot, :body)

    with {:ok, public} <-
           CMS.Tickets.Content.select_public(article, snapshot, context.actor),
         {:ok, _} <-
           CMS.Mentions.capture_article_in_transaction(
             public,
             snapshot,
             binding,
             context.operation_ref
           ),
         {:ok, :pass} <- CMS.Tickets.Content.delete_workspace(article, working_copy) do
      {:ok, :pass}
    end
  end

  defp ensure_ticket_number(%ArticleBinding{inner_id: inner_id} = binding, :published)
       when is_integer(inner_id) do
    {:ok, binding}
  end

  defp ensure_ticket_number(%ArticleBinding{} = binding, :published) do
    Numbering.assign_binding_inner_id(binding)
  end

  defp ensure_ticket_number(%ArticleBinding{} = binding, :draft), do: {:ok, binding}

  defp visibility_payload({%ArticleSnapshot{id: snapshot_id}, _working_copy}) do
    %{snapshot_id: snapshot_id}
  end

  defp visibility_payload(_snapshot), do: %{}

  defp lock_ticket_lifecycle(%Article{id: article_id}) do
    case Repo.one(
           from(lifecycle in ArticleLifecycle,
             where: lifecycle.article_id == ^article_id and lifecycle.thread == :ticket,
             lock: "FOR UPDATE"
           )
         ) do
      %ArticleLifecycle{} = lifecycle -> {:ok, lifecycle}
      nil -> {:error, ErrorCat.not_found()}
    end
  end

  defp lock_ticket_sources(ticket_id) do
    sources =
      from(link in Source,
        left_join: c in CMS.Model.Comment,
        on: c.id == link.comment_id,
        where: link.ticket_id == ^ticket_id,
        select: {coalesce(link.post_id, c.article_id), link.comment_id}
      )
      |> Repo.all()

    post_ids = Enum.map(sources, &elem(&1, 0)) |> Enum.uniq()
    comment_ids = for {_, id} <- sources, not is_nil(id), do: id

    _locked_posts =
      from(article in Article,
        join: lifecycle in ArticleLifecycle,
        on: lifecycle.article_id == article.id,
        where: article.id in ^post_ids,
        order_by: [asc: article.id],
        lock: "FOR UPDATE"
      )
      |> Repo.all()

    _locked_blocks =
      from(block in ArticleReviewBlock,
        where: block.article_id in ^post_ids and is_nil(block.resolved_at),
        order_by: [asc: block.article_id, asc: block.id],
        lock: "FOR UPDATE"
      )
      |> Repo.all()

    from(c in CMS.Model.CommentLifecycle,
      where: c.comment_id in ^comment_ids,
      order_by: c.comment_id,
      lock: "FOR UPDATE"
    )
    |> Repo.all()

    {:ok, :pass}
  end

  defp lock_public_post(community, post_id, actor) do
    with {:ok, _post, _binding} <- lock_post_source(community, post_id),
         {:ok, membership} <- CMS.Communities.PrivateMembers.context(community.id, actor.id),
         viewer = if(membership == :public, do: nil, else: actor),
         {:ok, post, public, revision, binding} <-
           CMS.Tickets.Query.source_post(community, post_id, viewer) do
      {:ok, post, public, revision, binding}
    end
  end

  defp lock_target(community, :comment, id) do
    with %CMS.Model.Comment{article_id: parent} <- Repo.get(CMS.Model.Comment, id),
         {:ok, article, binding} <- lock_article_source(community, parent),
         %CMS.Model.CommentLifecycle{} <-
           Repo.one(
             from(c in CMS.Model.CommentLifecycle, where: c.comment_id == ^id, lock: "FOR UPDATE")
           ) do
      {:ok, article, binding}
    else
      nil -> {:error, ErrorCat.post_not_public()}
      error -> error
    end
  end

  defp lock_target(community, type, id) do
    case lock_article_source(community, id) do
      {:ok, %Article{thread: ^type}, _} = result -> result
      _ -> {:error, ErrorCat.post_not_public()}
    end
  end

  defp lock_post_source(community, id), do: lock_target(community, :post, id)

  defp lock_article_source(community, post_id) do
    {:ok, :pass} = CMS.Articles.MutationLock.lock_community_admission(post_id)

    article =
      from(article in Article,
        where: article.id == ^post_id,
        lock: "FOR UPDATE"
      )
      |> Repo.one()

    lifecycle =
      from(lifecycle in ArticleLifecycle,
        where: lifecycle.article_id == ^post_id,
        lock: "FOR UPDATE"
      )
      |> Repo.one()

    _active_blocks =
      from(block in ArticleReviewBlock,
        where: block.article_id == ^post_id and is_nil(block.resolved_at),
        order_by: [asc: block.id],
        lock: "FOR UPDATE"
      )
      |> Repo.all()

    binding =
      from(binding in ArticleBinding,
        where: binding.article_id == ^post_id and binding.community_id == ^community.id,
        lock: "FOR UPDATE"
      )
      |> Repo.one()

    case {article, lifecycle, binding} do
      {%Article{} = article, %ArticleLifecycle{}, %ArticleBinding{} = binding} ->
        {:ok, article, binding}

      _ ->
        {:error, ErrorCat.post_not_public()}
    end
  end

  defp lock_source(source_id, ticket_id) do
    Repo.one(
      from(link in Source,
        where: link.id == ^source_id and link.ticket_id == ^ticket_id,
        lock: "FOR UPDATE"
      )
    )
  end

  defp lock_ticket(community, ticket_id, type) do
    with {:ok, state, article, _binding} <- lock_state(community, ticket_id),
         true <- state.type == type do
      {:ok, article, nil}
    else
      false -> {:error, ErrorCat.invalid_ticket_type()}
      _ -> {:error, ErrorCat.not_found()}
    end
  end

  defp lock_state(community, ticket_id) do
    # A Worker and its parent must serialize on the same row before either
    # transition checks the other side's status. Lock the parent first for all
    # Worker mutations to keep one lock order across commands.
    parent_id =
      Repo.one(
        from(worker in TicketWorker,
          where: worker.worker_ticket_id == ^ticket_id,
          select: worker.parent_ticket_id
        )
      )

    if parent_id do
      Repo.one(
        from(parent in TicketState,
          where: parent.article_id == ^parent_id,
          select: parent.article_id,
          lock: "FOR UPDATE"
        )
      )
    end

    query =
      from(state in TicketState,
        as: :ticket_state,
        join: article in Article,
        on: article.id == state.article_id and article.thread == :ticket,
        join: binding in ArticleBinding,
        on: binding.id == state.article_binding_id and binding.community_id == ^community.id,
        where: state.article_id == ^ticket_id,
        lock: "FOR UPDATE",
        select: {state, article, binding}
      )

    case Repo.one(query) do
      {%TicketState{} = state, %Article{} = article, %ArticleBinding{} = binding} ->
        {:ok, state, article, binding}

      nil ->
        {:error, ErrorCat.not_found()}
    end
  end

  defp ticket_content_for_clone(%Article{} = article) do
    case CMS.Tickets.Content.workspace(article) do
      {:ok, working_copy} ->
        with {:ok, body_bag} <- working_copy_body_bag(working_copy) do
          {:ok,
           %{
             title: working_copy.title,
             digest: working_copy.digest,
             body_bag: body_bag,
             source_working_copy: working_copy
           }}
        end

      {:error, :not_found} ->
        with {:ok, snapshot} <- CMS.Tickets.Content.public_snapshot(article),
             {:ok, body_bag} <- snapshot_body_bag(snapshot) do
          {:ok,
           %{
             title: snapshot.title,
             digest: snapshot.digest,
             body_bag: body_bag,
             source_snapshot: snapshot
           }}
        end
    end
  end

  defp clone_parent_ticket_refs(
         parent,
         %{source_working_copy: source_working_copy},
         target,
         target_working_copy
       ) do
    CMS.Tickets.Content.clone_working_copy_refs(
      parent,
      source_working_copy,
      target,
      target_working_copy
    )
  end

  defp clone_parent_ticket_refs(parent, %{source_snapshot: snapshot}, target, target_working_copy) do
    CMS.Tickets.Content.clone_snapshot_refs(parent, snapshot, target, target_working_copy)
  end

  defp snapshot_body_bag(%ArticleSnapshot{} = snapshot) do
    body_bag_from_fields(snapshot, :ticket)
  end

  defp working_copy_body_bag(%ArticleWorkingCopy{} = working_copy) do
    body_bag_from_fields(working_copy, :ticket)
  end

  defp body_bag_from_fields(document, thread) do
    stored_body = CMS.Articles.Body.document(document)
    body_hash = :crypto.hash(:sha256, stored_body.json) |> Base.encode16(case: :lower)

    BodyBag.cast(
      %{
        json: stored_body.json,
        markdown: stored_body.markdown,
        html: stored_body.html,
        toc: get_in(stored_body.markdown_toc || %{}, [:items]) || [],
        thumbnail: stored_body.thumbnail,
        plain_text: stored_body.plain_text,
        digest: document.digest,
        body_hash: body_hash,
        schema_version: stored_body.schema_version
      },
      thread: thread,
      allow_empty: true
    )
  end

  defp ticket_body_bag(attrs) do
    input = value(attrs, :body_bag)

    cond do
      is_map(input) ->
        BodyBag.cast(input, thread: :ticket)

      is_binary(value(attrs, :body)) ->
        case Jason.decode(value(attrs, :body)) do
          {:ok, decoded} when is_map(decoded) -> BodyBag.cast(decoded, thread: :ticket)
          _ -> BodyBag.cast(BodyBag.empty_doc(), thread: :ticket)
        end

      true ->
        BodyBag.cast(BodyBag.empty_doc(), thread: :ticket)
    end
  end

  defp required_title(attrs) do
    case value(attrs, :title) do
      title when is_binary(title) ->
        case String.trim(title) do
          "" -> {:error, ErrorCat.invalid_ticket_content()}
          title -> {:ok, title}
        end

      _ ->
        {:error, ErrorCat.invalid_ticket_content()}
    end
  end

  defp changed_content_attrs(%ArticleWorkingCopy{} = draft, attrs) do
    Enum.reduce_while([:title, :digest], {:ok, %{}}, fn field, {:ok, changed} ->
      if has_attr?(attrs, field) do
        normalized = normalize_content_field(field, value(attrs, field))

        case normalized do
          {:ok, value} ->
            if value == Map.get(draft, field) do
              {:cont, {:ok, changed}}
            else
              {:cont, {:ok, Map.put(changed, field, value)}}
            end

          {:error, reason} ->
            {:halt, {:error, reason}}
        end
      else
        {:cont, {:ok, changed}}
      end
    end)
  end

  defp normalize_content_field(:title, value) when is_binary(value) do
    title = String.trim(value)
    if title == "", do: {:error, ErrorCat.invalid_ticket_content()}, else: {:ok, title}
  end

  defp normalize_content_field(:digest, nil), do: {:ok, nil}

  defp normalize_content_field(:digest, value) when is_binary(value) do
    case String.trim(value) do
      "" -> {:ok, nil}
      digest -> {:ok, digest}
    end
  end

  defp normalize_content_field(_field, _value), do: {:error, ErrorCat.invalid_ticket_content()}

  defp maybe_save_ticket_draft(_article, attrs, _author, _lifecycle, draft)
       when map_size(attrs) == 0 do
    {:ok, draft}
  end

  defp maybe_save_ticket_draft(article, attrs, author, lifecycle, draft) do
    CMS.Tickets.Content.save_workspace(article, attrs, author,
      expected_lifecycle_version: lifecycle.version,
      revision: draft.revision
    )
  end

  defp changed_content_attrs(article, draft, attrs) do
    with {:ok, fields} <- changed_content_attrs(draft, attrs),
         {:ok, fields} <- changed_body_attrs(article, draft, attrs, fields) do
      {:ok, fields}
    end
  end

  defp changed_body_attrs(article, draft, attrs, fields) do
    case value(attrs, :body_bag) do
      nil ->
        {:ok, fields}

      input ->
        with {:ok, body_bag} <- BodyBag.cast(input, thread: article.thread) do
          next = BodyBag.to_document_attrs(body_bag)

          if next.json == CMS.Articles.Body.document(draft).json do
            {:ok, fields}
          else
            {:ok, Map.put(fields, :body_bag, input)}
          end
        else
          nil -> {:error, ErrorCat.invalid_ticket_content()}
          {:error, reason} -> {:error, reason}
        end
    end
  end

  defp update_ticket_fields(state, attrs) do
    changes = %{workflow_version: state.workflow_version + 1}

    changes =
      Enum.reduce([:priority, :planned_start_at, :planned_end_at], changes, fn field, acc ->
        if has_attr?(attrs, field), do: Map.put(acc, field, value(attrs, field)), else: acc
      end)

    state
    |> TicketState.changeset(changes)
    |> Repo.update()
  end

  defp insert_update(ticket_id, body, visibility, supersedes_id, actor) do
    body = String.trim(body)

    if body == "" do
      {:error, ErrorCat.invalid_ticket_content()}
    else
      published_at = if visibility == :public, do: DateTime.utc_now(:second), else: nil

      %TicketUpdate{}
      |> TicketUpdate.changeset(%{
        ticket_id: ticket_id,
        body: body,
        visibility: visibility,
        author_id: actor.id,
        published_at: published_at,
        supersedes_id: supersedes_id
      })
      |> Repo.insert()
    end
  end

  defp validate_supersedes(_ticket_id, _visibility, nil), do: {:ok, nil}

  defp validate_supersedes(ticket_id, :public, supersedes_id) when is_binary(supersedes_id) do
    case Ecto.UUID.cast(supersedes_id) do
      {:ok, supersedes_id} ->
        current_public_update =
          from(update in TicketUpdate,
            left_join: replacement in TicketUpdate,
            on: replacement.supersedes_id == update.id,
            where:
              update.id == ^supersedes_id and update.ticket_id == ^ticket_id and
                update.visibility == :public and is_nil(replacement.id)
          )

        if Repo.exists?(current_public_update) do
          {:ok, supersedes_id}
        else
          {:error, ErrorCat.invalid_ticket_content()}
        end

      :error ->
        {:error, ErrorCat.invalid_ticket_content()}
    end
  end

  defp validate_supersedes(_ticket_id, _visibility, _supersedes_id) do
    {:error, ErrorCat.invalid_ticket_content()}
  end

  defp update_visibility_value(:public, %TicketState{type: :user}), do: {:ok, :public}

  defp update_visibility_value(:public, %TicketState{}) do
    {:error, ErrorCat.invalid_ticket_type()}
  end

  defp update_visibility_value(:internal, _state), do: {:ok, :internal}

  defp update_visibility_value(_visibility, _state) do
    {:error, ErrorCat.invalid_ticket_content()}
  end

  defp ensure_update_lifecycle(:internal, _article, nil) do
    {:ok, :pass}
  end

  defp ensure_update_lifecycle(:internal, _article, _expected_lifecycle_version) do
    {:error, ErrorCat.invalid_ticket_content()}
  end

  defp ensure_update_lifecycle(:public, %Article{} = article, expected_lifecycle_version)
       when is_integer(expected_lifecycle_version) do
    with {:ok, lifecycle} <- lock_ticket_lifecycle(article),
         true <- lifecycle.version == expected_lifecycle_version do
      if lifecycle.state == :published and
           not Repo.exists?(
             from(block in ArticleReviewBlock,
               where: block.article_id == ^article.id and is_nil(block.resolved_at)
             )
           ) do
        {:ok, :pass}
      else
        {:error, ErrorCat.ticket_is_held()}
      end
    else
      false -> {:error, ErrorCat.version_conflict()}
      {:error, reason} -> {:error, reason}
    end
  end

  defp ensure_update_lifecycle(:public, _article, _expected_lifecycle_version) do
    {:error, ErrorCat.version_conflict()}
  end

  defp insert_state(article, binding, type, status) do
    %TicketState{}
    |> TicketState.changeset(%{
      article_id: article.id,
      article_binding_id: binding.id,
      type: type,
      status: status,
      priority: 1,
      rank: 0,
      workflow_version: 1
    })
    |> Repo.insert()
  end

  defp insert_post_link(ticket, post) do
    insert_link(%{ticket_id: ticket.id, type: :post, post_id: post.id})
  end

  defp insert_link(attrs) do
    with {:ok, link} <- Repo.insert(Source.changeset(%Source{}, attrs)),
         {:ok, _} <- CMS.Tickets.InteractionSources.register(link.type, Source.target_id(link)) do
      {:ok, link}
    else
      {:error, %Ecto.Changeset{} = changeset} ->
        if Enum.any?(changeset.errors, fn {_, {_, meta}} ->
             meta[:constraint_name] in [
               "ticket_source_scope_guard",
               "ticket_sources_ticket_post_check"
             ]
           end) do
          {:error, ErrorCat.post_not_public()}
        else
          {:error, changeset}
        end

      error ->
        error
    end
  end

  defp insert_post_ticket_activity(
         post,
         post_binding,
         action,
         ticket,
         ticket_binding,
         actor,
         operation_ref
       ) do
    resource = post |> Map.from_struct() |> Map.put(:community_id, post_binding.community_id)

    target = %{
      activity_type: :ticket,
      ref: ticket.id,
      inner_id: ticket_binding.inner_id
    }

    GroupherServer.Activity.log(resource, action,
      actor: actor,
      source: :api,
      operation_ref: operation_ref,
      target: target
    )
  end

  defp insert_worker(parent_id, worker_id) do
    %TicketWorker{}
    |> TicketWorker.changeset(%{parent_ticket_id: parent_id, worker_ticket_id: worker_id})
    |> Repo.insert()
  end

  defp insert_case_member(case_id, ticket_id) do
    case Repo.get_by(TicketCaseMember, case_ticket_id: case_id, user_ticket_id: ticket_id) do
      %TicketCaseMember{} = member ->
        {:ok, member, false}

      nil ->
        case %TicketCaseMember{}
             |> TicketCaseMember.changeset(%{case_ticket_id: case_id, user_ticket_id: ticket_id})
             |> Repo.insert() do
          {:ok, member} -> {:ok, member, true}
          {:error, reason} -> {:error, reason}
        end
    end
  end

  defp insert_case_worker(case_id, worker_id) do
    case Repo.get_by(TicketCaseWorker,
           case_ticket_id: case_id,
           worker_ticket_id: worker_id
         ) do
      %TicketCaseWorker{} = relation ->
        {:ok, relation, false}

      nil ->
        case %TicketCaseWorker{}
             |> TicketCaseWorker.changeset(%{
               case_ticket_id: case_id,
               worker_ticket_id: worker_id
             })
             |> Repo.insert() do
          {:ok, relation} -> {:ok, relation, true}
          {:error, reason} -> {:error, reason}
        end
    end
  end

  defp replace_assignees(ticket_id, community_id, user_logins) do
    user_logins = Enum.uniq(user_logins)

    if Enum.any?(user_logins, &(not is_binary(&1) or String.trim(&1) == "")) do
      {:error, ErrorCat.assignee_not_member()}
    else
      users =
        Repo.all(
          from(user in GroupherServer.Accounts.Model.User,
            where: user.login in ^user_logins,
            select: {user.id, user.login}
          )
        )

      user_ids = Enum.map(users, &elem(&1, 0))

      eligible_count =
        Repo.aggregate(
          from(member in CommunityAdmin,
            where: member.community_id == ^community_id and member.user_id in ^user_ids
          ),
          :count
        )

      current_ids =
        from(assignee in TicketAssignee,
          where: assignee.ticket_id == ^ticket_id,
          select: assignee.user_id,
          order_by: [asc: assignee.user_id]
        )
        |> Repo.all()

      next_ids = Enum.sort(user_ids)

      cond do
        length(users) != length(user_logins) ->
          {:error, ErrorCat.assignee_not_member()}

        eligible_count != length(next_ids) ->
          {:error, ErrorCat.assignee_not_member()}

        current_ids == next_ids ->
          {:ok, false}

        true ->
          Repo.delete_all(
            from(assignee in TicketAssignee, where: assignee.ticket_id == ^ticket_id)
          )

          Enum.reduce_while(next_ids, {:ok, :pass}, fn user_id, {:ok, _} ->
            case %TicketAssignee{}
                 |> TicketAssignee.changeset(%{ticket_id: ticket_id, user_id: user_id})
                 |> Repo.insert() do
              {:ok, _assignee} -> {:cont, {:ok, :pass}}
              {:error, reason} -> {:halt, {:error, reason}}
            end
          end)
          |> case do
            {:ok, :pass} -> {:ok, true}
            {:error, reason} -> {:error, reason}
          end
      end
    end
  end

  defp replace_tags(ticket_id, community_id, tag_ids) do
    if Enum.any?(tag_ids, &(not is_integer(&1) or &1 <= 0)) do
      {:error, ErrorCat.invalid_ticket_content()}
    else
      next_ids = Enum.uniq(tag_ids) |> Enum.sort()

      valid_count =
        Repo.aggregate(
          from(tag in CommunityTag,
            where:
              tag.id in ^next_ids and tag.community_id == ^community_id and tag.thread == :post
          ),
          :count
        )

      current_ids =
        from(tag in TicketTag,
          where: tag.ticket_id == ^ticket_id,
          select: tag.community_tag_id,
          order_by: [asc: tag.community_tag_id]
        )
        |> Repo.all()

      cond do
        valid_count != length(next_ids) ->
          {:error, ErrorCat.invalid_ticket_content()}

        current_ids == next_ids ->
          {:ok, false}

        true ->
          Repo.delete_all(from(tag in TicketTag, where: tag.ticket_id == ^ticket_id))

          Enum.reduce_while(next_ids, {:ok, :pass}, fn tag_id, {:ok, _} ->
            case %TicketTag{}
                 |> TicketTag.changeset(%{ticket_id: ticket_id, community_tag_id: tag_id})
                 |> Repo.insert() do
              {:ok, _tag} -> {:cont, {:ok, :pass}}
              {:error, reason} -> {:halt, {:error, reason}}
            end
          end)
          |> case do
            {:ok, :pass} -> {:ok, true}
            {:error, reason} -> {:error, reason}
          end
      end
    end
  end

  defp replace_facets(ticket_id, facets) do
    with {:ok, next_values} <- normalize_facets(facets) do
      current_values =
        from(facet in TicketFacet,
          where: facet.ticket_id == ^ticket_id,
          select: {facet.key, facet.value},
          order_by: [asc: facet.key, asc: facet.value]
        )
        |> Repo.all()

      if current_values == next_values do
        {:ok, false}
      else
        Repo.delete_all(from(facet in TicketFacet, where: facet.ticket_id == ^ticket_id))

        Enum.reduce_while(next_values, {:ok, :pass}, fn {key, value}, {:ok, _} ->
          case %TicketFacet{}
               |> TicketFacet.changeset(%{ticket_id: ticket_id, key: key, value: value})
               |> Repo.insert() do
            {:ok, _facet} -> {:cont, {:ok, :pass}}
            {:error, reason} -> {:halt, {:error, reason}}
          end
        end)
        |> case do
          {:ok, :pass} -> {:ok, true}
          {:error, reason} -> {:error, reason}
        end
      end
    end
  end

  defp normalize_facets(facets) do
    values =
      Enum.map(facets, fn facet ->
        key = facet |> value(:key) |> to_string() |> String.trim() |> String.downcase()
        facet_value = facet |> value(:value) |> to_string() |> String.trim() |> String.downcase()
        {key, facet_value}
      end)
      |> Enum.uniq()
      |> Enum.sort()

    valid? =
      Enum.all?(values, fn {key, facet_value} ->
        key in ["version", "os", "module"] and facet_value != "" and
          String.length(facet_value) <= 160
      end)

    if valid?, do: {:ok, values}, else: {:error, ErrorCat.invalid_ticket_content()}
  end

  defp maybe_increment_version(state, true), do: Lifecycle.increment_version(state)
  defp maybe_increment_version(state, false), do: {:ok, state}

  defp case_worker_is_member_owned?(case_id, worker_id) do
    Repo.exists?(
      from(member in TicketCaseMember,
        join: worker in TicketWorker,
        on: worker.parent_ticket_id == member.user_ticket_id,
        where: member.case_ticket_id == ^case_id and worker.worker_ticket_id == ^worker_id
      )
    )
  end

  defp delete_case_worker_refs(case_id, user_ticket_id) do
    {deleted_count, _} =
      Repo.delete_all(
        from(relation in TicketCaseWorker,
          join: worker in TicketWorker,
          on: worker.worker_ticket_id == relation.worker_ticket_id,
          where:
            relation.case_ticket_id == ^case_id and worker.parent_ticket_id == ^user_ticket_id
        )
      )

    {:ok, deleted_count}
  end

  defp invalidate_user_ticket_cache(
         community,
         state,
         binding,
         command_id,
         additional_post_ids \\ []
       )

  defp invalidate_user_ticket_cache(
         community,
         %TicketState{type: :user} = state,
         %ArticleBinding{} = binding,
         command_id,
         additional_post_ids
       ) do
    case binding.inner_id do
      inner_id when is_integer(inner_id) ->
        post_inner_ids =
          from(link in Source,
            join: post_binding in ArticleBinding,
            on:
              post_binding.article_id == link.post_id and
                post_binding.community_id == ^community.id,
            where: link.ticket_id == ^state.article_id and link.type == :post,
            select: post_binding.inner_id
          )
          |> Repo.all()
          |> Enum.reject(&is_nil/1)

        CMS.Tickets.Cache.projection_changed(
          community,
          state,
          binding,
          Enum.uniq(post_inner_ids ++ additional_post_ids),
          command_id
        )

      _ ->
        {:ok, :pass}
    end
  end

  defp invalidate_user_ticket_cache(_community, _state, _binding, _command_id, _ids) do
    {:ok, :pass}
  end

  defp has_visible_source?(community, ticket_id) do
    Repo.exists?(
      from(s in subquery(VisibleSources.publication_links(community)),
        where: s.ticket_id == ^ticket_id
      )
    )
  end

  defp public_ticket_publish_allowed?(community, ticket_id) do
    has_visible_source?(community, ticket_id) and
      not Repo.exists?(
        from(block in ArticleReviewBlock,
          where: block.article_id == ^ticket_id and is_nil(block.resolved_at)
        )
      )
  end

  defp ensure_linkable(%TicketState{type: :user}), do: {:ok, :pass}
  defp ensure_linkable(_state), do: {:error, ErrorCat.invalid_ticket_type()}

  defp maybe_insert_status_event(_ticket_id, from_status, %{status: from_status}, _context) do
    {:ok, :pass}
  end

  defp maybe_insert_status_event(ticket_id, from_status, state, context) do
    insert_status_event(
      ticket_id,
      from_status,
      state.status,
      context.actor,
      context.operation_ref
    )
  end

  defp enqueue_status_event(community, state, %TicketLog{} = activity, context) do
    Notifications.enqueue_activity(
      community,
      state,
      activity,
      context.actor,
      context.operation_ref
    )
  end

  defp enqueue_status_event(_community, _state, :pass, _context), do: {:ok, :pass}

  defp has_attr?(attrs, key) do
    Map.has_key?(attrs, key) or Map.has_key?(attrs, Atom.to_string(key))
  end

  defp attr_or_source(attrs, key, source) do
    if has_attr?(attrs, key), do: value(attrs, key), else: source
  end

  defp insert_status_event(ticket_id, from, to, actor, command_id) do
    log_ticket_activity(Repo.get!(Article, ticket_id), :work_status_changed, actor, command_id,
      payload: %{
        from_status: maybe_string(from),
        to_status: Atom.to_string(to)
      }
    )
  end

  defp insert_created_activity(article, actor, command_id) do
    log_ticket_activity(article, :created, actor, command_id)
  end

  defp insert_update_activity(article, %TicketUpdate{visibility: :public} = update, context) do
    {action, payload} =
      case update.supersedes_id do
        nil ->
          {:public_update_published, %{update_id: update.id}}

        supersedes_id ->
          {:public_update_superseded, %{update_id: update.id, supersedes_id: supersedes_id}}
      end

    log_ticket_activity(article, action, context.actor, context.operation_ref, payload: payload)
  end

  defp insert_update_activity(_article, %TicketUpdate{visibility: :internal}, _context) do
    {:ok, :pass}
  end

  defp log_ticket_activity(article, action, actor, operation_ref, opts \\ []) do
    case Repo.get_by(ArticleBinding, article_id: article.id) do
      %ArticleBinding{community_id: community_id} ->
        resource = article |> Map.from_struct() |> Map.put(:community_id, community_id)

        Activity.log(resource, action,
          actor: if(actor in [nil, :operations], do: :system, else: actor),
          source: if(actor == :operations, do: :operations, else: :api),
          operation_ref: operation_ref,
          event_ref: Keyword.get(opts, :event_ref),
          payload: Keyword.get(opts, :payload, %{}),
          metadata: Keyword.get(opts, :metadata, %{}),
          changed_fields: Keyword.get(opts, :changed_fields, [])
        )

      nil ->
        {:error, ErrorCat.not_found()}
    end
  end

  defp maybe_string(nil), do: nil
  defp maybe_string(value) when is_atom(value), do: Atom.to_string(value)

  defp value(attrs, key) do
    Map.get(attrs, key) || Map.get(attrs, Atom.to_string(key))
  end
end
