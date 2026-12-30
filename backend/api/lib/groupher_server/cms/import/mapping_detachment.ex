defmodule GroupherServer.CMS.Import.MappingDetachment do
  @moduledoc """
  管理员逐条核对历史来源后显式解除映射。证据只记录身份与版本，保留原始映射和文章。

      社区准入 -> 目标与文章锁 -> 复核当前权限 -> 固定证据 -> 一次性审计回执
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Repo}
  alias CMS.Articles.MutationLock
  alias CMS.Import.{Datasets, Jobs, Transaction}
  alias CMS.Import.Model.{Connection, ImportSourceMapping, MappingDetachment, MappingReview}
  alias CMS.Model.{Article, ArticleBinding, ArticlePublic, ArticleWorkingCopy, BindingInstance}
  alias CMS.Model.{Community, DocsCollection, DocsTreeNode}

  def review(community, actor, %{collection_id: collection, legacy_mapping_id: id} = input)
      when map_size(input) == 2 do
    authorized(community, actor, collection, id, fn review, mapping, article, connection ->
      case Repo.get(MappingDetachment, id) do
        nil -> {:ok, evidence(review, mapping, article, connection)}
        _ -> {:error, :import_intent_conflict}
      end
    end)
  end

  def review(_, _, _), do: {:error, :import_input_invalid}

  def detach(
        community,
        actor,
        %{
          collection_id: collection,
          legacy_mapping_id: id,
          command_id: command,
          evidence_digest: digest,
          reason: reason,
          action: :detach
        } = input
      )
      when map_size(input) == 6 and is_binary(command) and byte_size(command) == 36 and
             is_binary(digest) and byte_size(digest) == 64 and is_binary(reason) and
             byte_size(reason) in 1..500 do
    with {:ok, ^command} <- Ecto.UUID.cast(command),
         true <-
           String.valid?(reason) and String.trim(reason) != "" and
             not String.contains?(reason, <<0>>),
         true <- Regex.match?(~r/\A[a-f0-9]{64}\z/, digest) do
      authorized(community, actor, collection, id, fn review, mapping, article, connection ->
        resolve(review, mapping, article, connection, actor, input)
      end)
    else
      _ -> {:error, :import_input_invalid}
    end
  end

  def detach(_, _, _), do: {:error, :import_input_invalid}

  defp authorized(
         %Community{id: site_id} = community,
         %Accounts.Model.User{id: actor_id} = actor,
         collection,
         id,
         callback
       )
       when is_integer(site_id) and site_id > 0 and is_integer(actor_id) and actor_id > 0 and
              is_integer(id) and id > 0 and is_binary(collection) and byte_size(collection) == 36 do
    Transaction.run(fn ->
      with {:ok, ^collection} <- Ecto.UUID.cast(collection),
           {:ok, canonical} <- Jobs.admit(community, actor),
           {:ok, _} <-
             CMS.Gate.check_community_workflow_in_transaction(
               actor,
               :docs_queue_configure,
               canonical
             ),
           %DocsCollection{} <-
             Repo.one(
               from(c in DocsCollection,
                 where:
                   c.community_id == ^site_id and c.id == ^collection and is_nil(c.archived_at),
                 lock: "FOR UPDATE"
               )
             ),
           %MappingReview{} = review <-
             Repo.one(
               from(r in MappingReview,
                 where:
                   r.legacy_mapping_id == ^id and r.community_id == ^site_id and
                     r.collection_id == ^collection,
                 lock: "FOR UPDATE"
               )
             ),
           %ImportSourceMapping{} = mapping <-
             Repo.one(
               from(m in ImportSourceMapping,
                 where:
                   m.id == ^id and m.community_id == ^site_id and m.collection_id == ^collection,
                 lock: "FOR UPDATE"
               )
             ),
           {:ok, :pass} <- MutationLock.admit([mapping.thread_ref], [site_id], :exclusive),
           {:ok, :pass} <- MutationLock.lock_article_rows([mapping.thread_ref]),
           %Article{thread: :doc} = article <- Repo.get(Article, mapping.thread_ref),
           site = %{canonical | docs_collection_id: collection},
           {:ok, _} <- CMS.Gate.Access.Check.article(actor, :read_draft, article, site),
           {:ok, _} <- CMS.Gate.Access.Check.article(actor, :edit, article, site),
           {:ok, connection} <- verify_scope(review, mapping),
           {:ok, result} <- callback.(review, mapping, article, connection) do
        result
      else
        nil -> Repo.rollback(:import_job_not_found)
        :error -> Repo.rollback(:import_input_invalid)
        {:error, reason} -> Repo.rollback(reason)
        _ -> Repo.rollback(:import_forbidden)
      end
    end)
  end

  defp authorized(_, _, _, _, _), do: {:error, :import_input_invalid}

  defp verify_scope(review, mapping) do
    connection =
      Repo.one!(
        from(c in Connection,
          where: c.id == ^mapping.connection_id and c.community_id == ^review.community_id,
          lock: "FOR SHARE"
        )
      )

    ref =
      if connection.platform == :github,
        do: String.downcase(connection.source_ref),
        else: connection.source_ref

    if connection.platform == review.platform and ref == review.source_ref do
      {:ok, connection}
    else
      {:error, :import_intent_conflict}
    end
  end

  defp resolve(review, mapping, article, connection, actor, input) do
    command = %{
      community_id: review.community_id,
      actor_id: actor.id,
      command_id: input.command_id
    }

    case Repo.get_by(MappingDetachment, command) do
      %MappingDetachment{legacy_mapping_id: id, evidence_digest: digest, reason: reason} = receipt
      when id == review.legacy_mapping_id and digest == input.evidence_digest and
             reason == input.reason ->
        {:ok, receipt}

      nil ->
        current = evidence(review, mapping, article, connection)

        if current.evidence_digest == input.evidence_digest and
             is_nil(Repo.get(MappingDetachment, review.legacy_mapping_id)) do
          Repo.insert(%MappingDetachment{
            legacy_mapping_id: review.legacy_mapping_id,
            community_id: review.community_id,
            collection_id: review.collection_id,
            actor_id: actor.id,
            command_id: input.command_id,
            reason: input.reason,
            evidence_digest: current.evidence_digest,
            evidence: current.evidence
          })
        else
          {:error, :import_intent_conflict}
        end

      _ ->
        {:error, :import_intent_conflict}
    end
  end

  defp evidence(review, mapping, article, connection) do
    binding =
      Repo.one(
        from(b in ArticleBinding,
          join: i in BindingInstance,
          on:
            i.physical_binding_id == b.id and i.article_id == b.article_id and
              i.community_id == b.community_id and is_nil(i.closed_at),
          where: b.article_id == ^article.id and b.community_id == ^review.community_id,
          select: i.id
        )
      )

    positions =
      Repo.all(
        from(n in DocsTreeNode,
          where:
            n.doc_id == ^article.id and n.community_id == ^review.community_id and
              n.collection_id == ^review.collection_id and n.type == :page,
          order_by: [n.stage, n.node_id],
          select: [n.stage, n.node_id, n.updated_at]
        )
      )

    draft =
      Repo.one(
        from(w in ArticleWorkingCopy,
          where:
            w.article_id == ^article.id and w.scope_type == :default and
              w.scope_id == w.article_id,
          select: [w.id, w.revision]
        )
      )

    public = Repo.get(ArticlePublic, article.id)

    facts = %{
      "legacyMappingId" => mapping.id,
      "communityId" => mapping.community_id,
      "collectionId" => mapping.collection_id,
      "connectionId" => mapping.connection_id,
      "platform" => connection.platform,
      "sourceRef" => connection.source_ref,
      "connectionKey" => connection.connection_key,
      "externalRef" => mapping.external_ref,
      "sourceRevision" => mapping.source_revision,
      "sourceVersion" => mapping.source_version,
      "sourceHash" => mapping.source_hash,
      "groupherHash" => mapping.groupher_hash,
      "articleId" => article.id,
      "bindingInstanceId" => binding,
      "positions" => positions,
      "draft" => draft,
      "publicSnapshotId" => public && public.snapshot_id
    }

    evidence = Jason.decode!(Jason.encode!(facts))
    %{evidence: evidence, evidence_digest: Datasets.digest(Jason.encode!(evidence))}
  end
end
