defmodule GroupherServer.CMS.Mentions.SubscriptionInbox do
  @moduledoc """
  引用以被引用 Post 选择订阅，以发起 Post 的原选版确定展示。删除一条引用
  只能撤销对应理由，不得终止同选版的提及或其他订阅。

      原引用与选版 -> 两端绑定和收件人复核 -> 合并站内消息理由
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Messaging, Repo, Subs}
  alias CMS.Articles.EditMention
  alias CMS.Model.{Mentions.Relation, PostPublication}
  alias CMS.Mentions.SubscriptionSource

  @doc "在原消费事务内核对两端绑定、原操作及收件人。"
  def reconcile(%{type: :subs_reference_scan, payload: data, meta: meta} = source, recipient) do
    with true <- Repo.in_transaction?() and recipient != data.actor_id,
         {:ok, _} <- SubscriptionSource.verify(source),
         {:ok, references} <-
           Subs.reference_subscription_evidence_in_transaction(
             meta.operation_ref,
             data.source_scope,
             recipient
           ),
         true <- map_size(references) > 0 do
      project(data, meta, recipient)
    else
      false -> {:error, :reference_scope_unverified}
      {:error, _} = error -> error
    end
  end

  defp project(%{occurrence_type: "publication"} = data, meta, recipient) do
    case Repo.get_by(PostPublication,
           selection_operation_ref: meta.operation_ref,
           scope_ref: data.source_scope,
           selection_ref: data.snapshot_ref,
           author_id: data.actor_id,
           target_ref: data.source_ref
         ) do
      %PostPublication{} = fact ->
        Subs.reconcile_reference_publication_in_transaction(fact, recipient)

      nil ->
        {:error, :reference_scope_unverified}
    end
  end

  defp project(%{occurrence_type: "edit"} = data, meta, recipient) do
    with {:ok, mentions} <-
           EditMention.topic_evidence(meta.operation_ref, data.source_scope, recipient),
         {:ok, subscriptions} <-
           Subs.edit_subscription_evidence_in_transaction(
             meta.operation_ref,
             data.source_scope,
             recipient
           ) do
      Messaging.reconcile_article_edit_mention_in_transaction(%{
        recipient_id: recipient,
        actor_id: data.actor_id,
        scope: {:binding, data.source_scope},
        target_ref: data.source_ref,
        occurred_at: meta.occurred_at,
        source: {:edit, meta.operation_ref, Map.merge(mentions, subscriptions)},
        proof: :confirmed
      })
    end
  end

  @doc "只按原 Match 分类。分类不授予读取资格。"
  def reasons(recipient, rows) do
    refs =
      for row <- rows,
          {kind, ref, _} <- row.reasons,
          kind in ["subscription", "subscription_history"],
          do: ref

    if refs == [] do
      {:ok, MapSet.new()}
    else
      ids =
        Repo.all(
          from(m in Subs.Model.Match,
            where: m.recipient_id == ^recipient and m.match_ref in ^refs,
            where: m.condition_option_type == :post_reference,
            select: m.match_ref
          )
        )

      {:ok, MapSet.new(ids)}
    end
  end

  @doc "对原引用实例和被引用绑定登记读侧依赖。"
  def versions(recipient, anchors) do
    refs = Enum.map(anchors, & &1.match_ref)

    matches =
      Repo.all(
        from(m in Subs.Model.Match,
          where: m.recipient_id == ^recipient and m.match_ref in ^refs,
          where: m.condition_option_type == :post_reference,
          select: {m.match_ref, m.scope_ref, m.occurrence_ref}
        )
      )

    with true <- length(matches) == length(refs),
         {:ok, dependencies} <-
           CMS.Articles.PostInboxAccess.binding_dependencies(Enum.map(matches, &elem(&1, 1))) do
      state = instances(Enum.map(matches, &elem(&1, 2)))

      {:ok,
       Map.new(matches, fn {ref, scope, id} ->
         {ref, Map.put(Map.fetch!(dependencies, scope), "reference:#{id}", Map.fetch!(state, id))}
       end)}
    else
      _ -> {:error, :unavailable}
    end
  end

  @doc "按原实例而非新目标校验扫描依赖。"
  def verify_versions(versions) when map_size(versions) == 0, do: {:ok, :current}

  def verify_versions(versions) do
    original = Map.new(versions, fn {"reference:" <> id, state} -> {id, state} end)
    if instances(Map.keys(original)) == original, do: {:ok, :current}, else: {:error, :stale_scan}
  end

  defp instances(ids) do
    present = Repo.all(from(r in Relation, where: r.id in ^ids, select: r.id)) |> MapSet.new()
    Map.new(ids, fn id -> {id, if(MapSet.member?(present, id), do: 1, else: 2)} end)
  end
end
