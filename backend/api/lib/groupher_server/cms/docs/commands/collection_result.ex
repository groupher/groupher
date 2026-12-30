defmodule GroupherServer.CMS.Docs.Commands.CollectionResult do
  @moduledoc """
  首次提交与重放均按回执身份和当前管理权限读取有效集合。

      Confirmation -> CollectionResult -> authorized collection
  """
  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{Community, DocsCollection}

  @doc "只返回原操作指向的集合，即使默认入口后来已切换。"
  def present(
        %{data: %{"community_id" => id, "collection_id" => collection_id}},
        %Community{id: id} = community,
        actor
      ) do
    with {:ok, canonical} <- CMS.Gate.access_check(actor, :docs_queue_configure, community),
         {:ok, collection_id} <- Ecto.UUID.cast(collection_id),
         %DocsCollection{} = collection <-
           Repo.one(
             from(c in DocsCollection,
               where:
                 c.community_id == ^canonical.id and c.id == ^collection_id and
                   is_nil(c.archived_at)
             )
           ) do
      {:ok, collection}
    else
      {:error, _} = error -> error
      _ -> {:error, CMS.ErrorCat.command_result_unavailable()}
    end
  end

  def present(_, _, _), do: {:error, CMS.ErrorCat.command_result_unavailable()}
end
