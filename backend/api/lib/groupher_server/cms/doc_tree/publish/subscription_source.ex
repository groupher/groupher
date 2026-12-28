defmodule GroupherServer.CMS.DocTree.Publish.SubscriptionSource do
  @moduledoc "仅从真实封存发布取得文章成员与连续绑定。"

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

  @doc "校对封存成员、原 Receipt、绑定和当前公开读证。"
  def verify(%{type: :subs_doc_release_scan, payload: data, meta: meta}) do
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
