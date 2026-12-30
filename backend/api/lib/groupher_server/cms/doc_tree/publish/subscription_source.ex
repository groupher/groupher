defmodule GroupherServer.CMS.DocTree.Publish.SubscriptionSource do
  @moduledoc """
  仅从真实封存发布取得文章成员与连续绑定。

      封存发布成员 -> 当前公开范围 -> 绑定实例 -> 订阅扫描
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Repo, Subs}
  alias Accounts.Model.User
  alias CMS.Communities.PrivateMembers

  alias CMS.Model.{
    Article,
    BindingInstance,
    CommandReceipt,
    DocsCollection,
    DocsRelease,
    DocsReleaseArticle,
    DocsTreeNode
  }

  @doc "原发布事务中冻结本次公开的成员和规则边界。"
  def capture(community, release, published, operation) do
    if Subs.resource_enabled?() and published != [] do
      with true <- release.sealed and release.community_id == community.id,
           true <- is_binary(release.collection_id),
           true <- release.collection_id == community.docs_collection_id,
           {:ok, boundary} <- PrivateMembers.boundary_in_transaction(community.id),
           {:ok, domains} <- Subs.available_boundaries_in_transaction([community.ref]) do
        case domains[community.ref] do
          %{post_enabled_from_boundary: start} = domain when is_integer(start) ->
            register(
              community,
              release,
              published,
              Map.put(domain, :private_boundary, boundary),
              operation
            )

          _ ->
            {:ok, :disabled}
        end
      else
        false -> {:error, :doc_subscription_unverified}
        {:error, _} = error -> error
      end
    else
      {:ok, :disabled}
    end
  end

  defp register(community, release, published, domain, operation) do
    ids = Enum.map(published, & &1.article_id)

    query =
      from(i in BindingInstance,
        where: i.community_id == ^community.id and i.article_id in ^ids and is_nil(i.closed_at)
      )

    scopes = Map.new(Repo.all(query), &{&1.article_id, &1})
    viewer = if domain.private_boundary, do: Repo.get!(User, release.published_by_id)
    visible = visible_bindings(community.id, ids, viewer)
    placed = published_positions(release, ids)

    members =
      for member <- published,
          instance = scopes[member.article_id],
          MapSet.member?(placed, member.article_id),
          MapSet.member?(visible, instance.physical_binding_id) do
        {member, instance}
      end

    with {:ok, _} <-
           Subs.register_doc_resources_in_transaction(release, members, domain, operation) do
      {:ok, :registered}
    end
  end

  defp published_positions(release, ids) do
    from(node in DocsTreeNode,
      join: collection in DocsCollection,
      on: collection.id == node.collection_id and collection.community_id == node.community_id,
      where:
        node.community_id == ^release.community_id and
          node.collection_id == ^release.collection_id and is_nil(collection.archived_at) and
          node.stage == :public and node.type == :page and
          node.doc_id in ^ids,
      select: node.doc_id
    )
    |> Repo.all()
    |> MapSet.new()
  end

  defp visible_bindings(site_id, ids, viewer) do
    Article
    |> CMS.Gate.scope(viewer, :read, CMS.Gate.Context.Scope.Doc.public())
    |> where([a, gate_community: c], a.id in ^ids and c.id == ^site_id)
    |> select([a, gate_article_binding: b], b.id)
    |> Repo.all()
    |> MapSet.new()
  end

  @doc "仅在本人有权读取原社区内的已发布 Doc 时开放选项。"
  def scope(site, article, %User{} = actor) do
    with {:ok, proof} <- PrivateMembers.context(site.id, actor.id),
         viewer = if(proof == :public, do: nil, else: actor),
         %BindingInstance{} = instance <-
           Repo.one(
             from(i in BindingInstance,
               where: i.article_id == ^article.id and i.community_id == ^site.id,
               where: is_nil(i.closed_at)
             )
           ),
         true <- instance.community_ref == site.ref,
         true <- visible?(instance, viewer),
         true <- proof != :public or visible?(instance, actor) do
      {:ok,
       %{
         scope_ref: instance.id,
         target_ref: article.id,
         community_id: site.id,
         community_ref: site.ref,
         private_boundary: if(proof == :public, do: nil, else: proof.boundary),
         member_id: if(proof == :public, do: nil, else: proof.member_id)
       }}
    else
      _ -> {:error, :resource_unverified}
    end
  end

  def scope(_, _, _), do: {:error, :resource_unverified}

  defp visible?(instance, viewer) do
    bindings = visible_bindings(instance.community_id, [instance.article_id], viewer)
    MapSet.member?(bindings, instance.physical_binding_id)
  end

  @doc "按原发布及当前可读范围复核读侧依据。"
  def read_proof(%{payload: data, meta: meta} = source, match) do
    with true <- match.target_ref == data.target_ref and match.scope_ref == data.scope_ref,
         true <-
           match.occurrence_ref == data.origin_ref and match.selection_ref == data.snapshot_ref,
         true <-
           match.operation_ref == meta.operation_ref and match.occurred_at == meta.occurred_at,
         true <-
           match.community_ref == data.community_ref and match.rule_boundary == data.boundary,
         true <-
           match.post_generation == data.generation and
             match.post_enabled_from_boundary == data.enabled_from,
         {:ok, state} <- verify_source(source),
         %BindingInstance{} = instance <- Repo.get(BindingInstance, data.scope_ref),
         %User{} = viewer <- Repo.get(User, match.recipient_id),
         true <- match.private_boundary == Map.get(data, :private_boundary) do
      access =
        if state == :current and authorized?(instance, viewer, match) and
             visible?(instance, viewer) do
          :public
        else
          :terminated
        end

      {:ok, type} = occurrence_type(data)

      {:ok,
       %{
         access: access,
         actor_id: data.actor_id,
         target_ref: data.target_ref,
         occurrence_type: type,
         versions: %{}
       }}
    else
      _ -> {:error, :doc_subscription_unverified}
    end
  end

  @doc "首次发布按全局 Article 历史判定，镜像集合共用同一公开版本。"
  def occurrence_type(data) do
    prior =
      Repo.exists?(
        from(m in DocsReleaseArticle,
          join: r in DocsRelease,
          on: r.id == m.release_id and r.sealed,
          where: m.article_id == ^data.target_ref and m.action == :publish,
          where: r.id < ^data.release_id
        )
      )

    {:ok, if(prior, do: :edit, else: :publication)}
  end

  defp authorized?(_, _, %{private_boundary: nil, member_id: nil}), do: true

  defp authorized?(instance, viewer, %{private_boundary: boundary, member_id: member})
       when is_integer(boundary) and is_integer(member) do
    PrivateMembers.verify(instance.community_id, viewer.id, boundary, member) == {:ok, :eligible}
  end

  defp authorized?(_, _, _), do: false

  @doc "校对封存成员、原 Receipt、绑定和当前公开读证。"
  def verify(%{payload: data} = source) do
    with %BindingInstance{} = instance <- Repo.get(BindingInstance, data.scope_ref),
         {:ok, :pass} <-
           CMS.Articles.MutationLock.admit([data.target_ref], [instance.community_id], :exclusive) do
      verify_source(source)
    else
      _ -> {:error, :doc_subscription_unverified}
    end
  end

  defp verify_source(%{type: :subs_doc_release_scan, payload: data, meta: meta}) do
    with true <- Repo.in_transaction?(),
         %DocsRelease{sealed: true} = release <- Repo.get(DocsRelease, data.release_id),
         true <-
           release.published_by_id == data.actor_id and release.published_at == meta.occurred_at,
         %DocsReleaseArticle{action: :publish, snapshot_id: snapshot} <-
           Repo.get_by(DocsReleaseArticle, release_id: release.id, article_id: data.target_ref),
         true <- snapshot == data.snapshot_ref and data.origin_ref == snapshot,
         %CommandReceipt{
           initiator_type: "user",
           initiator_key: actor,
           confirmation: %{
             "data" => %{
               "release_id" => release_id,
               "community_id" => site_id,
               "collection_id" => collection_id
             }
           }
         } <-
           Repo.get_by(CommandReceipt, operation_ref: meta.operation_ref),
         true <- actor == Integer.to_string(data.actor_id),
         true <- release_id == release.id and site_id == release.community_id,
         true <- is_binary(collection_id) and collection_id == release.collection_id,
         %BindingInstance{} = instance <- Repo.get(BindingInstance, data.scope_ref),
         true <- meta.suboperation_ref == "#{instance.id}:first",
         true <-
           instance.community_id == release.community_id and
             instance.article_id == data.target_ref,
         true <- instance.community_ref == data.community_ref,
         {:ok, current} <- PrivateMembers.boundary(instance.community_id),
         boundary = Map.get(data, :private_boundary),
         true <-
           (is_nil(boundary) and current == 0) or
             (is_integer(boundary) and boundary > 0 and boundary <= current) do
      viewer = if boundary, do: Repo.get!(User, data.actor_id)

      if is_nil(instance.closed_at) and visible?(instance, viewer) and
           MapSet.member?(published_positions(release, [data.target_ref]), data.target_ref) do
        {:ok, :current}
      else
        {:ok, :terminated}
      end
    else
      _ -> {:error, :doc_subscription_unverified}
    end
  end
end
