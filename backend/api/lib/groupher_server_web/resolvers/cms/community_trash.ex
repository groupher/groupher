defmodule GroupherServerWeb.Resolvers.CMS.CommunityTrash do
  @moduledoc """
  Resolves actor-scoped ordinary Community Article Trash operations.

      GraphQL args -> Pagi -> CMS Context boundary
  """

  alias GroupherServer.{CMS, Pagi}

  @doc "Pages local article trash for a community the actor can resolve, restricted to one thread."
  def page(_root, %{community_ref: ref, thread: thread} = args, %{context: %{cur_user: actor}}) do
    with {:ok, pagi} <- Pagi.from_input(Map.get(args, :pagi)) do
      CMS.page_community_trash(target(ref, thread, args), actor, thread, pagi)
    end
  end

  @doc "Reads one local trash record by ID, community, and thread for the actor."
  def get(_root, %{community_ref: ref, thread: thread, id: id} = args, %{
        context: %{cur_user: actor}
      }) do
    CMS.community_trash(target(ref, thread, args), actor, thread, id)
  end

  defp target(ref, :doc, args), do: {ref, args[:collection_id]}
  defp target(ref, _, _), do: ref

  def doc_members(
        %{community: %CMS.Model.Community{} = community, id: id, record_revision: revision},
        args,
        %{context: %{cur_user: actor}}
      ) do
    revision = Map.get(args, :record_revision) || revision

    with {:ok, pagi} <- Pagi.from_input(Map.get(args, :pagi)) do
      CMS.page_community_trash_doc_members(community, actor, id, revision, pagi)
    end
  end

  def doc_members(_, _, _), do: {:error, CMS.resource_not_found_error()}

  @doc "Hides one local article after resolving the community, permission, and thread."
  def hide(
        _root,
        %{community_ref: ref, thread: thread, article_id: id, command_id: command_id},
        %{context: %{cur_user: actor}}
      ) do
    CMS.hide_community_trash(ref, thread, id, actor, command_id)
  end

  @doc "Restores one locally hidden article after checking permission, thread, and revision."
  def restore(
        _root,
        %{
          community_ref: ref,
          thread: thread,
          article_id: article_id,
          id: id,
          record_revision: revision,
          command_id: command_id
        },
        %{context: %{cur_user: actor}}
      ) do
    CMS.restore_community_trash(ref, thread, article_id, id, revision, actor, command_id)
  end
end
