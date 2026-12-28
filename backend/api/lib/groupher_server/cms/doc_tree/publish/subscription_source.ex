defmodule GroupherServer.CMS.DocTree.Publish.SubscriptionSource do
  @moduledoc """
  仅从真实封存发布取得文章成员与连续绑定。

      封存发布成员 -> 当前公开范围 -> 绑定实例 -> 订阅扫描
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo, Subs}
  alias CMS.Model.{Article, BindingInstance, CommandReceipt, DocsRelease, DocsReleaseArticle}

  @doc "原发布事务中冻结本次公开的成员和规则边界。"
  def capture(community, release, published, operation) do
    if Subs.resource_enabled?() and published != [] do
      with {:ok, domains} <- Subs.available_boundaries_in_transaction([community.ref]) do
        case domains[community.ref] do
          %{post_enabled_from_boundary: start} = domain when is_integer(start) ->
            register(community, release, published, domain, operation)

          _ ->
            {:ok, :disabled}
        end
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
    visible = public_articles(community.id, ids)

    Enum.reduce_while(published, {:ok, :registered}, fn member, result ->
      case {scopes[member.article_id], MapSet.member?(visible, member.article_id)} do
        {%BindingInstance{} = instance, true} ->
          case Subs.register_doc_resource_in_transaction(
                 release,
                 member,
                 instance,
                 domain,
                 operation
               ) do
            {:ok, _} -> {:cont, result}
            {:error, _} = error -> {:halt, error}
          end

        {_, false} ->
          {:cont, result}

        _ ->
          {:halt, {:error, :doc_subscription_scope_missing}}
      end
    end)
  end

  defp public_articles(site_id, ids) do
    Article
    |> CMS.Gate.scope(nil, :read, CMS.Gate.Context.Scope.Doc.public())
    |> where([a, gate_community: c], a.id in ^ids and c.id == ^site_id)
    |> select([a], a.id)
    |> Repo.all()
    |> MapSet.new()
  end

  @doc "仅在本人和匿名均可读取当前连续绑定时开放 Doc 选项。"
  def scope(site, article, actor) do
    with {:ok, _} <-
           CMS.Gate.access_check(actor, :read, %{id: article.id, thread: :doc, community: site}),
         true <- MapSet.member?(public_articles(site.id, [article.id]), article.id),
         %BindingInstance{} = instance <-
           Repo.one(
             from(i in BindingInstance,
               where: i.article_id == ^article.id and i.community_id == ^site.id,
               where: is_nil(i.closed_at)
             )
           ) do
      {:ok,
       %{
         scope_ref: instance.id,
         target_ref: article.id,
         community_id: site.id,
         community_ref: site.ref
       }}
    else
      _ -> {:error, :resource_unverified}
    end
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
         %CMS.Model.Community{} = site <- Repo.get(CMS.Model.Community, instance.community_id),
         %GroupherServer.Accounts.Model.User{} = viewer <-
           Repo.get(GroupherServer.Accounts.Model.User, match.recipient_id),
         %Article{} = article <- Repo.get(Article, data.target_ref) do
      access =
        if state == :current and
             match?(
               {:ok, _},
               CMS.Gate.access_check(viewer, :read, %{
                 id: article.id,
                 thread: :doc,
                 community: site
               })
             ),
           do: :public,
           else: :terminated

      previous? =
        Repo.exists?(
          from(member in DocsReleaseArticle,
            join: release in DocsRelease,
            on: release.id == member.release_id,
            where:
              release.sealed and release.community_id == ^site.id and
                release.id < ^data.release_id,
            where: member.article_id == ^data.target_ref and member.action == :publish
          )
        )

      {:ok,
       %{
         access: access,
         actor_id: data.actor_id,
         target_ref: data.target_ref,
         occurrence_type: if(previous?, do: :edit, else: :publication),
         versions: %{}
       }}
    else
      _ -> {:error, :doc_subscription_unverified}
    end
  end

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
         %CommandReceipt{initiator_type: "user", initiator_key: actor} <-
           Repo.get_by(CommandReceipt, operation_ref: meta.operation_ref),
         true <- actor == Integer.to_string(data.actor_id),
         %BindingInstance{} = instance <- Repo.get(BindingInstance, data.scope_ref),
         true <- meta.suboperation_ref == "#{instance.id}:first",
         true <-
           instance.community_id == release.community_id and
             instance.article_id == data.target_ref,
         true <- instance.community_ref == data.community_ref do
      if is_nil(instance.closed_at) and
           MapSet.member?(
             public_articles(release.community_id, [data.target_ref]),
             data.target_ref
           ) do
        {:ok, :current}
      else
        {:ok, :terminated}
      end
    else
      _ -> {:error, :doc_subscription_unverified}
    end
  end
end
