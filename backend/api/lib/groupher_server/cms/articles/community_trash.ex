defmodule GroupherServer.CMS.Articles.CommunityTrash do
  @moduledoc """
  Owner for Community Article Trash operations.

  The Web boundary only supplies transport values. This module resolves the
  readable Community, authorizes the operation, verifies the requested thread,
  and delegates writes to the receipt-backed Commands.

      community ref -> Public/Admin Community -> Passport/Thread -> Trash Command
  """

  alias GroupherServer.CMS

  alias CMS.Articles.{
    Commands.CommunityHide,
    Commands.CommunityRestore,
    CommunityTrashQuery
  }

  alias CMS.Articles.ErrorCat, as: ArticleErrorCat
  alias CMS.{FrontDesk, Gate}
  alias CMS.Gate.PassportAccess, as: Passport
  alias CMS.Model.Community

  @ordinary [:post, :blog, :changelog]

  @doc "Pages local article trash for a readable Community and one thread."
  def page(community_ref, actor, thread, pagi) do
    with {:ok, %Community{} = community} <- read_target(community_ref, actor, thread) do
      CommunityTrashQuery.page(community, actor, thread, pagi)
    end
  end

  @doc "Reads one local trash record by ID, Community, and thread."
  def get(community_ref, actor, thread, id) do
    with {:ok, %Community{} = community} <- read_target(community_ref, actor, thread) do
      case CommunityTrashQuery.get(community, actor, thread, id) do
        {:ok, %{thread: :doc} = item} -> {:ok, Map.put(item, :community, community)}
        result -> result
      end
    end
  end

  @doc "Pages Doc Trash members for an already resolved Community."
  def doc_members(%Community{} = community, actor, id, revision, pagi) do
    CommunityTrashQuery.doc_members(community, actor, id, revision, pagi)
  end

  @doc "Hides a local Article through its receipt-backed Command."
  def hide_with_receipt(community_ref, thread, article_id, actor, command_id)
      when thread in @ordinary do
    with {:ok, %Community{} = community} <- community(community_ref, actor),
         {:ok, :pass} <- authorize_mutation(community, actor, "community.article.hide", thread),
         {:ok, :pass} <- match_thread(article_id, thread) do
      community
      |> CommunityHide.execute(article_id, actor, command_id)
      |> normalize_binding_error()
    end
  end

  def hide_with_receipt(_community_ref, _thread, _article_id, _actor, _command_id) do
    {:error, ArticleErrorCat.unsupported_community_trash_thread()}
  end

  @doc "Restores a local Article through its receipt-backed Command."
  def restore_with_receipt(
        community_ref,
        thread,
        article_id,
        trash_id,
        revision,
        actor,
        command_id
      )
      when thread in @ordinary do
    with {:ok, %Community{} = community} <- community(community_ref, actor),
         {:ok, :pass} <-
           authorize_mutation(community, actor, "community.article.restore", thread),
         {:ok, :pass} <- match_thread(article_id, thread) do
      community
      |> CommunityRestore.execute(article_id, trash_id, revision, actor, command_id)
      |> normalize_binding_error()
    end
  end

  def restore_with_receipt(
        _community_ref,
        _thread,
        _article_id,
        _trash_id,
        _revision,
        _actor,
        _command_id
      ) do
    {:error, ArticleErrorCat.unsupported_community_trash_thread()}
  end

  # An Article bound only to another Community has no local binding; the
  # observable trash contract reports that as a missing local binding. A local
  # binding with missing lifecycle facts stays lifecycle_not_found.
  defp normalize_binding_error(
         {:error, %{reason: :lifecycle_not_found, details: %{missing: :article_binding}}}
       ) do
    {:error, ArticleErrorCat.binding_not_found()}
  end

  defp normalize_binding_error(result), do: result

  defp match_thread(article_id, thread) do
    with {:ok, true} <- CommunityTrashQuery.article_thread_matches?(article_id, thread) do
      {:ok, :pass}
    else
      _ -> {:error, Gate.ErrorCat.resource_not_found()}
    end
  end

  defp authorize_mutation(community, actor, action, thread) do
    with {:ok, scope} <- Passport.community_scope(actor, community),
         {:ok, true} <- GroupherServer.Passport.allowed?(actor, scope, action, thread) do
      {:ok, :pass}
    else
      _ -> {:error, Gate.ErrorCat.resource_not_found()}
    end
  end

  defp read_target({ref, id}, actor, :doc) when is_binary(id) do
    with {:ok, community} <- community(ref, actor),
         {:ok, site} <- CMS.Docs.Collections.target(community, id) do
      {:ok, site}
    else
      _ -> {:error, Gate.ErrorCat.resource_not_found()}
    end
  end

  defp read_target(_, _, :doc), do: {:error, Gate.ErrorCat.resource_not_found()}
  defp read_target(ref, actor, _), do: community(ref, actor)

  defp community(community_ref, actor) do
    case FrontDesk.community(community_ref, actor, mode: :public) do
      {:ok, %Community{} = community} -> {:ok, community}
      {:error, _reason} -> FrontDesk.community(community_ref, actor, mode: :admin)
    end
  end
end
