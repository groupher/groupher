defmodule GroupherServer.CMS.DocTree.Publish.SiteLock do
  @moduledoc """
  Serializes Docs site writes on a Collection before Queue and content locks.

      admitted command transaction -> site advisory lock -> Queue -> Article content

  The caller owns the transaction and Gate admission. This lock is independent
  of Queue initialization and remains held until transaction commit or rollback.
  """

  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.Community
  alias Helper.ORM.AdvisoryLock

  @doc "Acquires the Collection's site lock in the current transaction."
  def acquire(%Community{id: id, docs_collection_id: collection_id} = community)
      when is_integer(id) and id > 0 and is_binary(collection_id) do
    with true <- Repo.in_transaction?(),
         {:ok, ^collection_id} <- Ecto.UUID.cast(collection_id),
         {:ok, :acquired} <- AdvisoryLock.acquire!("docs_site:#{id}:#{collection_id}"),
         {:ok, _} <- CMS.Docs.Collections.target(community, collection_id) do
      {:ok, :acquired}
    else
      false -> {:error, :transaction_required}
      :error -> {:error, :invalid_docs_site}
      {:error, _} = error -> error
    end
  end

  def acquire(_community), do: {:error, :invalid_docs_site}
end
