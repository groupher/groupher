defmodule GroupherServer.CMS.Articles.BindingPersist do
  @moduledoc """
  Owns the persistence mechanics used by Article binding Commands inside the
  transaction established by Gate or `CMS.Command`.

      stable Article
        -> mirror / move / unmirror
        -> peer ArticleBinding rows

  Callers are `Articles.Commands.*`; this module is not a product command boundary.
  Its writes preserve the stable Article identity and explicitly manage
  Community-local data when a binding is moved or removed. Docs use their tree
  and branch commands instead of this module.
  """

  import Ecto.Query

  alias GroupherServer.{Accounts, Analysis, CMS, Repo}
  alias CMS.Articles.ErrorCat, as: ArticleErrorCat
  alias CMS.ArtimentMentions.MentionsGraph.Revision, as: Revision
  alias Accounts.Model.CollectFolderEntry
  alias CMS.Articles.{BindingInstances, MutationLock, Numbering}
  alias CMS.Articles.CoAuthors.Effects, as: CoAuthorEffects

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticleBindingTag,
    ArticleLifecycle,
    Community,
    PinnedArticle
  }

  alias CMS.Tickets.Model.Source

  @ordinary_threads [:post, :blog, :changelog]

  @doc """
  Moves an Article between explicit source and destination Communities.

  The caller owns the surrounding transaction and aggregate lock.

  ## Examples

      BindingPersist.move(article, source, destination, operation_ref)
      #=> {:ok, canonical_article} | {:error, reason}
  """
  @spec move(Article.t(), Community.t(), Community.t(), Ecto.UUID.t()) ::
          {:ok, Article.t()} | {:error, term()}
  def move(article, source, destination, operation_ref) do
    move_in_transaction(article, source, destination, operation_ref)
  end

  defp move_in_transaction(
         %Article{thread: thread} = article,
         %Community{id: source_community_id} = source,
         %Community{} = destination,
         operation_ref
       )
       when thread in @ordinary_threads do
    with {:ok, :pass} <-
           MutationLock.admit([article.id], [source_community_id, destination.id], :binding_write),
         {:ok, :pass} <- Analysis.lock_metric_binding_changes(),
         %Article{} = article <- lock_article(article),
         {:ok, binding} <- source_binding(article.id, source_community_id),
         {:ok, :pass} <- ensure_no_ticket_link(thread, article.id, source_community_id),
         {:ok, :different_community} <- ensure_different_community(source, destination),
         {:ok, destination_binding} <- prepare_destination(article, destination),
         {:ok, _} <-
           CoAuthorEffects.article_visibility_changed(article, [source.id, destination.id]),
         {:ok, binding} <- move_binding(binding, destination_binding, destination, operation_ref),
         {:ok, _binding} <- Numbering.assign_binding_inner_id(binding),
         {:ok, :pass} <- Revision.bump() do
      {:ok, article}
    else
      nil -> {:error, :article_not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  defp move_in_transaction(%Article{thread: :doc}, %Community{}, %Community{}, _operation_ref) do
    {:error, :unsupported_for_doc}
  end

  defp move_in_transaction(%Article{thread: :ticket}, %Community{}, %Community{}, _operation_ref) do
    {:error, ArticleErrorCat.ticket_binding_unsupported()}
  end

  @doc """
  Ensures the ordinary Article has its Community binding before publication.

  The caller owns the surrounding publish transaction.

  ## Examples

      BindingPersist.ensure_binding(article, community)
      #=> {:ok, %ArticleBinding{}} | {:error, reason}
  """
  @spec ensure_binding(Article.t(), Community.t()) ::
          {:ok, ArticleBinding.t()} | {:error, term()}
  def ensure_binding(%Article{thread: thread} = article, %Community{} = community)
      when thread in @ordinary_threads do
    with {:ok, :pass} <- MutationLock.admit([article.id], [community.id], :binding_write),
         %Article{} = canonical <- lock_article(article),
         {:ok, binding} <- source_binding(canonical.id, community.id),
         {:ok, [_]} <- BindingInstances.resolve_active_scopes_in_transaction([binding]) do
      {:ok, binding}
    else
      nil -> {:error, :article_not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  def ensure_binding(%Article{thread: :doc}, %Community{}), do: {:error, :unsupported_for_doc}

  @doc """
  Adds an ordinary Article to a Community without changing stable identity.

  ## Examples

      BindingPersist.mirror(article, community, operation_ref)
      #=> {:ok, %ArticleBinding{}} | {:error, reason}
  """
  @spec mirror(Article.t(), Community.t(), Ecto.UUID.t()) ::
          {:ok, ArticleBinding.t()} | {:error, term()}
  def mirror(article, community, operation_ref) do
    mirror_in_transaction(article, community, operation_ref)
  end

  defp mirror_in_transaction(
         %Article{thread: thread} = article,
         %Community{} = community,
         operation_ref
       )
       when thread in @ordinary_threads do
    with {:ok, :pass} <- MutationLock.admit([article.id], [community.id], :binding_write),
         %Article{} = article <- lock_article(article),
         existing <-
           Repo.get_by(ArticleBinding, article_id: article.id, community_id: community.id),
         {:ok, binding} <- mirror_binding(existing, article, community, operation_ref),
         {:ok, binding} <- Numbering.assign_binding_inner_id(binding),
         {:ok, :pass} <- maybe_bump_mirror(existing, binding) do
      {:ok, binding}
    else
      nil -> {:error, :article_not_found}
      {:error, reason} -> {:error, reason}
    end
  end

  defp mirror_in_transaction(%Article{thread: :doc}, %Community{}, _operation_ref) do
    {:error, :unsupported_for_doc}
  end

  defp mirror_in_transaction(_, _, _), do: {:error, :invalid_article_binding}

  defp maybe_bump_mirror(
         %ArticleBinding{inner_id: inner_id},
         %ArticleBinding{inner_id: inner_id}
       )
       when not is_nil(inner_id) do
    {:ok, :pass}
  end

  defp maybe_bump_mirror(_existing, _binding), do: Revision.bump()

  @doc """
  Removes one ArticleBinding while preserving the published Article identity.

  ## Examples

      BindingPersist.unmirror(article, community, operation_ref)
      #=> {:ok, :done} | {:error, reason}
  """
  @spec unmirror(Article.t(), Community.t(), Ecto.UUID.t()) :: {:ok, :done} | {:error, term()}
  def unmirror(article, community, operation_ref) do
    unmirror_in_transaction(article, community, operation_ref)
  end

  defp unmirror_in_transaction(
         %Article{thread: thread} = article,
         %Community{} = community,
         operation_ref
       )
       when thread in @ordinary_threads do
    with {:ok, :pass} <- MutationLock.admit([article.id], [community.id], :binding_write),
         {:ok, :pass} <- Analysis.lock_metric_binding_changes(),
         %Article{} = locked_article <- lock_article(article),
         %ArticleBinding{} = binding <- lock_binding(locked_article.id, community.id),
         {:ok, :pass} <- ensure_no_ticket_link(thread, locked_article.id, community.id),
         {:ok, :pass} <- ensure_can_remove_published_article(locked_article.id, binding),
         {:ok, :pass} <- ensure_binding_not_collected(binding),
         {:ok, [instance]} <- BindingInstances.resolve_active_scopes_in_transaction([binding]),
         {:ok, _} <- CoAuthorEffects.article_visibility_changed(locked_article, [community.id]),
         {:ok, {:closed, [_]}} <-
           BindingInstances.close_in_transaction([instance], operation_ref, :unbind),
         {:ok, _deleted} <- Repo.delete(binding),
         {:ok, :pass} <- Revision.bump() do
      {:ok, :done}
    else
      nil -> {:error, ArticleErrorCat.binding_not_found()}
      {:error, reason} -> {:error, reason}
    end
  end

  defp unmirror_in_transaction(%Article{thread: :doc}, %Community{}, _operation_ref) do
    {:error, :unsupported_for_doc}
  end

  defp unmirror_in_transaction(%Article{thread: :ticket}, %Community{}, _operation_ref) do
    {:error, ArticleErrorCat.ticket_binding_unsupported()}
  end

  defp unmirror_in_transaction(_, _, _), do: {:error, :invalid_article_binding}

  defp ensure_no_ticket_link(_thread, article_id, _community_id) do
    if Repo.exists?(Source.for_parent(article_id)) do
      {:error, ArticleErrorCat.post_linked_to_ticket()}
    else
      {:ok, :pass}
    end
  end

  defp lock_binding(article_id, community_id) do
    ArticleBinding
    |> where(
      [binding],
      binding.article_id == ^article_id and binding.community_id == ^community_id
    )
    |> lock("FOR UPDATE")
    |> Repo.one()
  end

  defp source_binding(article_id, community_id) do
    case lock_binding(article_id, community_id) do
      %ArticleBinding{} = binding -> {:ok, binding}
      nil -> {:error, :source_article_binding_not_found}
    end
  end

  defp ensure_can_remove_published_article(_article_id, %ArticleBinding{inner_id: nil}) do
    {:ok, :pass}
  end

  defp ensure_can_remove_published_article(article_id, %ArticleBinding{}) do
    lifecycle = Repo.get_by(ArticleLifecycle, article_id: article_id)

    case lifecycle do
      %ArticleLifecycle{state: :published, thread: thread} ->
        public_binding_ids = CMS.Articles.Pagination.public_binding_ids(thread)

        binding_count =
          Repo.aggregate(
            from(binding in ArticleBinding,
              where:
                binding.article_id == ^article_id and binding.id in subquery(public_binding_ids) and
                  not is_nil(binding.inner_id)
            ),
            :count
          )

        if binding_count <= 1 do
          {:error, :published_article_requires_community}
        else
          {:ok, :pass}
        end

      _lifecycle ->
        {:ok, :pass}
    end
  end

  # Serializes the last-public-binding check among Post binding writers. Comment
  # numbering can still update the Post row while a different binding is removed.
  defp lock_article(%Article{id: id, thread: :post}) do
    {:ok, :acquired} = Helper.ORM.AdvisoryLock.acquire!("article_bindings:#{id}")
    Repo.one(from(a in Article, where: a.id == ^id, lock: "FOR KEY SHARE"))
  end

  defp lock_article(%Article{id: article_id}) do
    Article
    |> where([article], article.id == ^article_id)
    |> lock("FOR NO KEY UPDATE")
    |> Repo.one()
  end

  defp ensure_different_community(%Community{id: source_id}, %Community{id: destination_id}) do
    if destination_id == source_id do
      {:error, :already_in_community}
    else
      {:ok, :different_community}
    end
  end

  defp prepare_destination(%Article{} = article, %Community{id: destination_id}) do
    case Repo.get_by(ArticleBinding, article_id: article.id, community_id: destination_id) do
      nil ->
        {:ok, nil}

      %ArticleBinding{} = destination_binding ->
        {:ok, destination_binding}
    end
  end

  defp move_binding(source_binding, nil, destination, operation_ref) do
    with {:ok, [source]} <-
           BindingInstances.resolve_active_scopes_in_transaction([source_binding]),
         {:ok, {:closed, [_]}} <-
           BindingInstances.close_in_transaction([source], operation_ref, :move),
         {:ok, _} <-
           delete_source_local_data(source_binding.article_id, source_binding.community_id),
         {:ok, moved_binding} <-
           source_binding
           |> ArticleBinding.changeset(%{community_id: destination.id, inner_id: nil})
           |> Repo.update(),
         {:ok, _instance} <- BindingInstances.open_in_transaction(moved_binding, operation_ref),
         {:ok, :pass} <-
           Analysis.metric_event_reassign_binding(moved_binding.id, destination.id) do
      {:ok, moved_binding}
    end
  end

  defp move_binding(
         source_binding,
         %ArticleBinding{} = destination_binding,
         destination,
         operation_ref
       ) do
    with {:ok, :pass} <- ensure_binding_not_collected(source_binding),
         {:ok, [source, _target]} <-
           BindingInstances.resolve_active_scopes_in_transaction([
             source_binding,
             destination_binding
           ]),
         {:ok, {:closed, [_]}} <-
           BindingInstances.close_in_transaction([source], operation_ref, :merge),
         {:ok, _} <-
           delete_source_local_data(source_binding.article_id, source_binding.community_id),
         {:ok, :pass} <-
           Analysis.metric_event_merge_binding(
             source_binding.id,
             destination_binding.id,
             destination.id
           ),
         {:ok, _deleted} <- Repo.delete(source_binding) do
      {:ok, destination_binding}
    end
  end

  defp ensure_binding_not_collected(%ArticleBinding{id: binding_id}) do
    if Repo.exists?(
         from(entry in CollectFolderEntry, where: entry.article_binding_id == ^binding_id)
       ) do
      {:error, :article_binding_collected}
    else
      {:ok, :pass}
    end
  end

  defp delete_source_local_data(article_id, source_community_id) do
    binding_ids =
      ArticleBinding
      |> where(article_id: ^article_id, community_id: ^source_community_id)
      |> select([binding], binding.id)
      |> Repo.all()

    Repo.delete_all(from(tag in ArticleBindingTag, where: tag.article_binding_id in ^binding_ids))

    Repo.delete_all(from(pin in PinnedArticle, where: pin.article_binding_id in ^binding_ids))

    {:ok, :pass}
  end

  defp mirror_binding(nil, article, community, operation_ref) do
    attrs = %{article_id: article.id, community_id: community.id}

    with {:ok, binding} <- %ArticleBinding{} |> ArticleBinding.changeset(attrs) |> Repo.insert(),
         {:ok, _instance} <- BindingInstances.open_in_transaction(binding, operation_ref) do
      {:ok, binding}
    end
  end

  defp mirror_binding(%ArticleBinding{} = existing, _article, _community, _operation_ref) do
    with {:ok, [_]} <- BindingInstances.resolve_active_scopes_in_transaction([existing]) do
      {:ok, existing}
    end
  end
end
