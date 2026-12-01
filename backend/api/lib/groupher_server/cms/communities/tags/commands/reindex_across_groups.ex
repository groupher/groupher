defmodule GroupherServer.CMS.Communities.Tags.Commands.ReindexTagsAcrossGroups do
  @moduledoc """
  Reindexes tags across groups inside the command receipt identity.

      GraphQL -> ReindexTagsAcrossGroups -> Receipt claim / recovery
        -> Gate -> Tags batch update + taxonomy Outbox
  """

  use GroupherServer.CommandPipeline,
    adapter: GroupherServer.CMS.CommandPipelineAdapter

  import Ecto.Query, only: [from: 2]

  alias GroupherServer.{Accounts, CMS, Repo}

  alias CMS.Command.IntentCodec
  alias CMS.Communities.Tags.Commands.TagSupport
  alias CMS.Communities.Tags.Commands.ReindexTagsConfirmation
  alias CMS.Communities.Tags.Mutation
  alias CMS.Gate
  alias CMS.Model.{Community, CommunityTag}
  alias Accounts.Model.User
  alias Helper.T

  @doc "Reorders tags across groups in a Community thread through the command pipeline."
  @spec execute(Community.t() | String.t(), atom(), list(), User.t(), Ecto.UUID.t()) ::
          T.domain_res(atom())
  def execute(community_ref, thread, tags, %User{} = actor, command_id) do
    with {:ok, command_id} <- TagSupport.command_id(command_id),
         {:ok, community} <- TagSupport.community(community_ref) do
      run_reindex(community, %{thread: thread, tags: normalize_tags(tags)}, actor, command_id)
    end
  end

  @pipeline operation: :tags_reindex_across_groups,
            confirmation: ReindexTagsConfirmation,
            target: :community,
            params: :params
  receipt_pipeline run_reindex(community, params, actor, command_id) do
    gate(fn candidate -> Gate.check_in_transaction(actor, :community_tag_reindex, candidate) end)

    change(fn canonical, operation_ref ->
      Mutation.reindex(canonical, params.thread, params.tags, operation_ref: operation_ref)
    end)

    confirm(fn _done ->
      community
      |> affected_rows(params)
      |> then(fn {:ok, rows} -> reindex_confirmation(params.thread, rows) end)
    end)

    present(fn _confirmation -> {:ok, :done} end)
  end

  defp affected_rows(community, %{thread: thread, tags: tags}) do
    ids = Enum.map(tags, & &1.id)

    rows =
      from(tag in CommunityTag,
        where: tag.id in ^ids and tag.community_id == ^community.id and tag.thread == ^thread,
        order_by: [asc: tag.id],
        select: %{
          "tag_id" => tag.id,
          "group_id" => tag.group_id,
          "index" => tag.index
        }
      )
      |> Repo.all()

    {:ok, rows}
  end

  defp reindex_confirmation(thread, rows) do
    case IntentCodec.digest_value(rows) do
      {:ok, digest} ->
        data = %{
          "thread" => Atom.to_string(thread),
          "count" => length(rows),
          "order_digest" => digest
        }

        {:ok, %ReindexTagsConfirmation{data: data}}

      {:error, _reason} ->
        {:error, CMS.ErrorCat.command_invalid_result()}
    end
  end

  defp normalize_tags(tags) when is_list(tags) do
    tags
    |> Enum.map(fn tag ->
      %{
        id: cast(:id, Map.get(tag, :id)),
        group_id: cast(:id, Map.get(tag, :group_id)),
        index: cast(:integer, Map.get(tag, :index))
      }
    end)
    |> Enum.sort_by(fn tag -> {sort_rank(tag.id), tag.id} end)
  end

  defp normalize_tags(tags), do: tags

  defp cast(type, value) do
    case Ecto.Type.cast(type, value) do
      {:ok, casted} -> casted
      :error -> value
    end
  end

  defp sort_rank(id) when is_integer(id), do: 0
  defp sort_rank(_id), do: 1
end
