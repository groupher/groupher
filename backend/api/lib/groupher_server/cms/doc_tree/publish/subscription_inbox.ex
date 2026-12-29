defmodule GroupherServer.CMS.DocTree.Publish.SubscriptionInbox do
  @moduledoc """
  封存 Doc 选版的站内交接。提及和订阅使用同一快照、原绑定和收件人。
  原发布成员与当前读取权限分别复核，订阅不能替代提及证据。
  私有发布按原成员实例核对读证，重新加入后旧实例仍失效。

      原 Doc 发布 -> 提及与订阅证据 -> 收件人站内发生
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Messaging, Repo, Subs}
  alias CMS.Articles.{EditMention, PostInboxAccess}
  alias CMS.DocTree.Publish.SubscriptionSource
  alias CMS.Model.{BindingInstance, DocsRelease, DocsReleaseArticle}

  @doc "原事件由订阅消费者验签，重新加载原发布和全部同次理由。"
  def reconcile(%{type: :subs_doc_release_scan, payload: data, meta: meta} = event, recipient) do
    with true <- Repo.in_transaction?() and recipient != data.actor_id,
         {:ok, status} <- SubscriptionSource.verify(event),
         {:ok, type} <- occurrence_type(data) do
      fact = %{
        recipient_id: recipient,
        actor_id: data.actor_id,
        scope: {:binding, data.scope_ref},
        target_ref: data.target_ref,
        occurred_at: meta.occurred_at,
        source: {type, data.snapshot_ref, %{}},
        proof: :confirmed
      }

      case status do
        :current -> project(fact, type, data)
        :terminated -> Messaging.withdraw_article_edit_mention_in_transaction(fact)
      end
    else
      false -> {:error, :doc_subscription_unverified}
      {:error, _} = error -> error
    end
  end

  def reconcile(_, _), do: {:error, :doc_subscription_unverified}

  defp project(fact, type, data) do
    with {:ok, mentions} <-
           EditMention.doc_evidence(data.snapshot_ref, data.scope_ref, fact.recipient_id, type),
         {:ok, subscriptions} <-
           Subs.doc_subscription_evidence_in_transaction(
             data.snapshot_ref,
             data.scope_ref,
             fact.recipient_id
           ),
         true <- map_size(subscriptions) > 0 do
      evidence = Map.merge(mentions, subscriptions)
      source = {type, data.snapshot_ref, evidence}
      Messaging.reconcile_article_edit_mention_in_transaction(%{fact | source: source})
    else
      false -> {:error, :doc_subscription_unverified}
      {:error, _} = error -> error
    end
  end

  defp occurrence_type(data) do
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

  @doc "按原快照和连续范围识别 Doc 候选，分类本身不授予阅读资格。"
  def notice_ids([]), do: {:ok, MapSet.new()}

  def notice_ids(rows) do
    snapshots = Enum.map(rows, &elem(&1.occurrence, 1))
    scopes = Enum.map(rows, &elem(&1.scope, 1))

    keys = release_keys(snapshots, scopes)

    ids =
      for row <- rows,
          MapSet.member?(keys, {elem(row.occurrence, 1), elem(row.scope, 1)}),
          into: MapSet.new(),
          do: row.notice_id

    {:ok, ids}
  end

  defp release_keys(snapshots, scopes) do
    Repo.all(
      from(m in DocsReleaseArticle,
        join: release in DocsRelease,
        on: release.id == m.release_id and release.sealed,
        join: scope in BindingInstance,
        on: scope.article_id == m.article_id and scope.community_id == release.community_id,
        where: m.action == :publish and m.snapshot_id in ^snapshots and scope.id in ^scopes,
        select: {m.snapshot_id, scope.id}
      )
    )
    |> MapSet.new()
  end

  @doc "核对原快照与成员实例，使用当前 Doc Gate 返回发起页面定位。"
  def proofs(_, []), do: {:ok, {MapSet.new(), %{}, %{}}}

  def proofs(recipient, rows) do
    with true <- Repo.in_transaction?(),
         %Accounts.Model.User{} = viewer <- Repo.get(Accounts.Model.User, recipient),
         anchors = anchors(rows),
         true <- length(anchors) in 1..500,
         {:ok, reasons} <- checked_reasons(recipient, anchors),
         scopes = Enum.map(anchors, & &1.scope_ref) |> Enum.uniq(),
         {:ok, dependencies} <- PostInboxAccess.binding_dependencies(scopes),
         {:ok, locations} <- EditMention.locations(:doc, viewer, scopes) do
      results(rows, reasons, dependencies, locations)
    else
      _ -> {:error, :unavailable}
    end
  end

  defp anchors(rows) do
    for %{scope: {"binding", scope}, occurrence: {type, snapshot}} = row <- rows,
        {reason, ref, generation} <- row.reasons,
        reason in ["subscription", "subscription_history"] do
      %{
        occurrence_type: if(type == "publication", do: :publication, else: :edit),
        occurrence_ref: snapshot,
        scope_ref: scope,
        actor_id: row.actor_id,
        occurred_at: row.occurred_at,
        generation: generation,
        match_ref: ref
      }
    end
  end

  defp checked_reasons(recipient, anchors) do
    anchors
    |> Enum.chunk_every(100)
    |> Enum.reduce_while({:ok, %{}}, fn batch, {:ok, acc} ->
      case Subs.verify_doc_reads_in_transaction(recipient, batch) do
        {:ok, proofs} -> {:cont, {:ok, Map.merge(acc, proofs)}}
        {:error, _} -> {:halt, {:error, :unavailable}}
      end
    end)
  end

  defp results(rows, reasons, dependencies, locations) do
    Enum.reduce_while(rows, {:ok, {MapSet.new(), %{}, %{}}}, fn row,
                                                                {:ok, {ids, versions, targets}} ->
      scope = elem(row.scope, 1)
      target = locations[scope]

      with {:ok, version} <- Map.fetch(dependencies, scope),
           {:ok, allowed} <- allowed?(row, reasons, target) do
        versions = Map.put(versions, row.notice_id, version)

        if allowed do
          place = Map.take(target, [:community, :title, :inner_id]) |> Map.put(:thread, :doc)

          {:cont,
           {:ok,
            {MapSet.put(ids, row.notice_id), versions, Map.put(targets, row.notice_id, place)}}}
        else
          {:cont, {:ok, {ids, versions, targets}}}
        end
      else
        _ -> {:halt, {:error, :unavailable}}
      end
    end)
  end

  defp allowed?(row, evidence, target) do
    Enum.reduce_while(row.reasons, {:ok, false}, fn {type, ref, _}, {:ok, allowed} ->
      with %{target_ref: article, access: access, eligibility: status} <- evidence[ref],
           true <- type in ["subscription", "subscription_history"] do
        current = type == "subscription" and status == :eligible
        history = row.read and status in [:eligible, :suspended, :terminated]
        visible = access == :public and not is_nil(target) and target.article_id == article
        {:cont, {:ok, allowed or (visible and (current or history))}}
      else
        _ -> {:halt, {:error, :unavailable}}
      end
    end)
  end
end
