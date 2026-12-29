defmodule GroupherServer.Messaging.PostInbox do
  @moduledoc """
  受控装配的 Post 站内交接。来源在原事务内确认当前访问、完整 R 集合及各项 Match。
  缺证保留原工作，只有已证事实进入统一归因。

      Post 来源 -> 完整提及与订阅依据 -> 站内归因或整条撤回
  """

  import Ecto.Query

  alias GroupherServer.{CMS, Messaging, Repo, Subs}
  alias CMS.Model.{Mentions.Receipt, PostPublication}
  alias Messaging.NotificationStore

  @doc "直接证明和订阅依据只作用于同一 P1、原范围和本人。"
  def reconcile_in_transaction(%PostPublication{} = fact, recipient, direct, subscriptions)
      when is_map(direct) and is_map(subscriptions) and is_integer(recipient) and recipient > 0 do
    with true <-
           Subs.publication_enabled?(),
         true <- Repo.in_transaction?(),
         true <- Enum.all?(Map.keys(subscriptions), &match?({:subscription, _}, &1)),
         {:ok, evidence} <- complete_direct(fact, recipient, direct),
         {:ok, reasons} <- direct_reasons(evidence, subscriptions) do
      NotificationStore.reconcile_post_projection(
        %{
          recipient_id: recipient,
          actor_id: fact.author_id,
          scope: {:binding, fact.scope_ref},
          target_ref: fact.target_ref,
          occurred_at: fact.occurred_at,
          source: {:publication, fact.occurrence_ref, reasons},
          proof: :confirmed
        },
        Map.get(direct, :projection, :continuous)
      )
    else
      false -> {:error, :invalid_post_inbox}
      {:error, _} = error -> error
    end
  end

  def reconcile_in_transaction(_, _, _, _), do: {:error, :invalid_post_inbox}

  @doc "仅在已核实原范围永久关闭的来源事务中撤销原发生。"
  def withdraw_in_transaction(%PostPublication{} = fact, recipient) do
    if Subs.publication_enabled?() and
         Repo.in_transaction?() do
      NotificationStore.withdraw(%{
        recipient_id: recipient,
        actor_id: fact.author_id,
        scope: {:binding, fact.scope_ref},
        occurred_at: fact.occurred_at,
        source: {:publication, fact.occurrence_ref, %{}},
        proof: :withdrawn
      })
    else
      {:error, :invalid_post_inbox}
    end
  end

  @doc "只检查同一原 P1、绑定和收件人的已确认提及历史。"
  def confirmed_default?(%PostPublication{} = fact, recipient) do
    Repo.exists?(
      from(n in "notice_facts",
        join: r in "notice_reasons",
        on: r.notice_id == n.id,
        where:
          n.recipient_id == ^recipient and n.scope_type == "binding" and
            n.scope_ref == ^fact.scope_ref and n.occurrence_type == "publication" and
            n.occurrence_ref == ^fact.occurrence_ref and r.type == "mention" and
            not is_nil(r.confirmed_at)
      ),
      prefix: "messaging"
    )
  end

  @doc "默认装配只核对原直接提及，不读取或写入订阅来源。"
  def reconcile_default_in_transaction(%PostPublication{} = fact, recipient, groups, evidence) do
    with true <- Repo.in_transaction?(),
         {:ok, evidence} <-
           complete_direct(fact, recipient, %{receipts: groups, evidence: evidence}),
         {:ok, reasons} <- direct_reasons(evidence, %{}) do
      NotificationStore.reconcile(%{
        recipient_id: recipient,
        actor_id: fact.author_id,
        scope: {:binding, fact.scope_ref},
        target_ref: fact.target_ref,
        occurred_at: fact.occurred_at,
        source: {:publication, fact.occurrence_ref, reasons},
        proof: :confirmed
      })
    else
      false -> {:error, :invalid_post_inbox}
      {:error, _} = error -> error
    end
  end

  defp complete_direct(fact, recipient, %{receipts: groups, evidence: evidence})
       when is_map(groups) and is_map(evidence) do
    key = {fact.occurrence_ref, fact.scope_ref, recipient}

    with {:ok, receipts} when is_list(receipts) and length(receipts) <= 500 <-
           Map.fetch(groups, key),
         true <- Enum.all?(receipts, &original_receipt?(&1, fact, recipient)),
         keys =
           MapSet.new(receipts, &{fact.occurrence_ref, fact.scope_ref, &1.instance_id, recipient}),
         true <- MapSet.size(keys) == length(receipts),
         true <- keys == MapSet.new(Map.keys(evidence)),
         true <-
           Enum.all?(receipts, fn receipt ->
             (is_nil(receipt.revoked_at) and is_nil(receipt.withdrawn_at)) or
               evidence[{fact.occurrence_ref, fact.scope_ref, receipt.instance_id, recipient}] ==
                 :terminated
           end) do
      {:ok, evidence}
    else
      _ -> {:error, :direct_evidence_pending}
    end
  end

  defp complete_direct(_, _, _), do: {:error, :direct_evidence_pending}

  defp original_receipt?(%Receipt{} = receipt, fact, recipient) do
    receipt.recipient_id == recipient and receipt.scope_type == :binding and
      receipt.scope_ref == fact.scope_ref and receipt.occurrence_type == :publication and
      receipt.occurrence_ref == fact.occurrence_ref and receipt.source_type == :post and
      receipt.source_ref == fact.target_ref and receipt.selection_ref == fact.selection_ref and
      receipt.occurred_at == fact.occurred_at
  end

  defp original_receipt?(_, _, _), do: false

  defp direct_reasons(direct, subscriptions) do
    Enum.reduce_while(direct, {:ok, subscriptions}, fn
      {{_, _, instance, _}, state}, {:ok, reasons} ->
        case evidence(state) do
          {:ok, reason} -> {:cont, {:ok, Map.put(reasons, {:mention, instance}, reason)}}
          {:error, _} = error -> {:halt, error}
        end
    end)
  end

  defp evidence({:with_email, state, email}) do
    with {:ok, reason} <- evidence(state) do
      {:ok, %{reason | authorized: true, revoked: false, email: email}}
    end
  end

  defp evidence({:enabled, {generation, generation}})
       when is_integer(generation) and generation > 0 do
    {:ok,
     %{
       role: :proven,
       authorized: true,
       revoked: false,
       inbox: {generation, generation},
       email: nil
     }}
  end

  defp evidence(:terminated) do
    {:ok, %{role: :proven, authorized: false, revoked: true, inbox: nil, email: nil}}
  end

  defp evidence(:pending), do: {:error, :direct_evidence_pending}
  defp evidence(_), do: {:error, :invalid_post_inbox}
end
