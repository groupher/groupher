defmodule GroupherServer.CMS.Comments.ResourceSolution do
  @moduledoc """
  仅在显式隔离中登记实际解答变化。绑定实例和原规则边界须同事务冻结。

      Gate -> PostSolution + Activity -> 原发生扫描
  """

  import Ecto.Query
  alias GroupherServer.{Activity, CMS, EventHub, Messaging, Repo, Subs}
  alias Activity.Model.PostLog
  alias CMS.Model.{BindingInstance, CommandReceipt, PostPublication}
  alias EventHub.Model.Event

  @actions [:solution_accepted, :solution_replaced, :solution_revoked]

  @doc "命令无变化时没有 Activity，因此没有第二次发生。"
  def capture(post, comment, actor, community, operation, mode \\ :explicit)

  def capture(%{thread: :post} = post, comment, actor, community, operation, mode) do
    if Subs.resource_enabled?() do
      case Repo.one(
             from(log in PostLog,
               where:
                 log.article_id == ^post.id and log.operation_ref == ^operation and
                   log.action in ^@actions
             )
           ) do
        nil -> {:ok, :unchanged}
        %PostLog{} = log -> register(log, comment, actor, community, mode)
      end
    else
      {:ok, :outside}
    end
  end

  def capture(_, _, _, _, _, _), do: {:ok, :outside}

  defp register(log, comment, actor, community, mode) do
    with true <- log.action in @actions and log.community_id == community.id,
         true <- log.actor_ref == actor.login and log.target_type == "comment",
         true <- log.target_ref == to_string(comment.inner_id || comment.id),
         %BindingInstance{} = instance <-
           Repo.one(
             from(i in BindingInstance,
               where: i.article_id == ^log.article_id and i.community_id == ^community.id,
               where: is_nil(i.closed_at)
             )
           ),
         {:ok, %PostPublication{}} <- publication(instance.id, mode),
         {:ok, domains} <- Subs.boundaries_in_transaction([instance.community_ref]) do
      case Map.fetch!(domains, instance.community_ref) do
        %{post_enabled_from_boundary: nil} ->
          {:ok, :disabled}

        domain ->
          Subs.register_post_solution_in_transaction(log, instance, domain, actor.id, comment.id)
      end
    else
      {:ok, :outside} = result -> result
      _ -> {:error, :resource_unverified}
    end
  end

  defp publication(scope, mode) do
    case Repo.get_by(PostPublication, scope_ref: scope) do
      %PostPublication{} = publication -> {:ok, publication}
      nil when mode == :deletion -> {:ok, :outside}
      nil -> {:error, :resource_unverified}
    end
  end

  @doc "操作凭据和原事件必须指向同次实际解答变化。"
  def verify(data, meta) do
    with %PostLog{} = log <- Repo.get_by(PostLog, event_ref: data.origin_ref),
         true <- log.operation_ref == meta.operation_ref and log.occurred_at == meta.occurred_at,
         true <- original_activity?(log, data.target_ref, data.action, data.comment_ref),
         receipt = Repo.get_by(CommandReceipt, operation_ref: log.operation_ref),
         true <- receipt_matches?(receipt, log, data.actor_id, data.comment_id) do
      {:ok, %{log: log, actor_id: data.actor_id}}
    else
      _ -> {:error, :resource_unverified}
    end
  end

  @doc "收件人读锁内批量核对原范围和可见性，不反向锁定 CMS 资源。"
  def read_proofs(matches) do
    sources = Enum.map(matches, & &1.source_event_id)
    refs = Enum.map(matches, & &1.occurrence_ref)

    query =
      from(e in Event,
        join: log in PostLog,
        on:
          log.event_ref in ^refs and log.operation_ref == e.operation_ref and
            fragment("?->>'origin_ref' = CAST(? AS text)", e.payload, log.event_ref),
        left_join: receipt in CommandReceipt,
        on: receipt.operation_ref == log.operation_ref,
        join: instance in BindingInstance,
        on:
          instance.article_id == log.article_id and instance.community_id == log.community_id and
            fragment("?->>'scope_ref' = CAST(? AS text)", e.payload, instance.id),
        join: publication in PostPublication,
        on: publication.scope_ref == instance.id,
        where:
          e.id in ^sources and e.type == "subs_post_solution_scan" and e.payload_version == 1,
        where: e.suboperation_ref == "first" and is_nil(e.causation_id),
        where: log.action in ^@actions,
        select: {e, log, receipt, instance, publication}
      )

    rows = Repo.all(query)
    publications = Enum.map(rows, fn {_, _, _, _, p} -> p.occurrence_ref end)

    with {:ok, states} <- CMS.Articles.PostPublications.verify(publications) do
      verify_read_rows(
        matches,
        Map.new(rows, fn {e, _, _, _, _} = row -> {e.id, row} end),
        states
      )
    end
  end

  defp verify_read_rows(matches, rows, states) do
    Enum.reduce_while(matches, {:ok, %{}}, fn match, {:ok, acc} ->
      case rows[match.source_event_id] do
        {source, log, receipt, instance, publication} ->
          with true <- verified_read?(match, source, log, receipt, instance, publication),
               %{status: state} when state in [:public, :terminated, :unavailable] <-
                 states[publication.occurrence_ref] do
            access =
              if Subs.verify_membership(match, %{
                   community_id: instance.community_id,
                   private_boundary: data_boundary(source)
                 }) == {:ok, :eligible},
                 do: state,
                 else: :terminated

            proof = %{access: access, actor_id: source.payload["actor_id"], match: match}
            {:cont, {:ok, Map.put(acc, match.match_ref, proof)}}
          else
            _ -> {:halt, {:error, :resource_unverified}}
          end

        _ ->
          {:halt, {:error, :resource_unverified}}
      end
    end)
  end

  defp data_boundary(source), do: source.payload["private_boundary"]

  defp verified_read?(match, source, log, receipt, instance, publication) do
    data = source.payload
    actor = data["actor_id"]
    comment_id = data["comment_id"]

    is_integer(actor) and actor > 0 and is_integer(comment_id) and comment_id > 0 and
      original_activity?(log, data["target_ref"], data["action"], data["comment_ref"]) and
      receipt_matches?(receipt, log, actor, comment_id) and
      data["origin_ref"] == log.event_ref and match.occurrence_ref == log.event_ref and
      match.resource_occurrence == "solution:" <> log.event_ref and
      source.operation_ref == match.operation_ref and match.operation_ref == log.operation_ref and
      source.occurred_at == match.occurred_at and match.occurred_at == log.occurred_at and
      match.target_ref == log.article_id and data["target_ref"] == log.article_id and
      match.scope_ref == instance.id and match.resource_scope_ref == instance.id and
      match.community_ref == instance.community_ref and
      data["community_ref"] == instance.community_ref and
      match.private_boundary == data["private_boundary"] and
      is_nil(publication.private_boundary) == is_nil(match.private_boundary) and
      match.selection_ref == publication.selection_ref and match.rule_boundary == data["boundary"] and
      match.post_generation == data["generation"] and
      match.post_enabled_from_boundary == data["enabled_from"]
  end

  defp original_activity?(log, article_id, action, comment_ref) do
    log.action in @actions and Atom.to_string(log.action) == action and
      log.article_id == article_id and log.target_type == "comment" and
      log.target_ref == comment_ref
  end

  defp receipt_matches?(nil, _, _, _), do: true

  defp receipt_matches?(receipt, log, actor_id, comment_id) do
    receipt.initiator_type == "user" and receipt.initiator_key == Integer.to_string(actor_id) and
      valid_action?(log.action, receipt.command) and
      confirmation_matches?(receipt.confirmation, log.article_id, comment_id)
  end

  defp confirmation_matches?(nil, _, _), do: true

  defp confirmation_matches?(confirmation, article_id, comment_id) do
    confirmation["data"]["article_id"] == article_id and
      confirmation["data"]["comment_id"] == Integer.to_string(comment_id)
  end

  @doc "站内解答发生只携原订阅原因及原范围。"
  def reconcile(fact, match, state, eligibility) do
    {proof, evidence} =
      cond do
        state == :closed -> {:withdrawn, %{}}
        eligibility == :terminated -> {:subscription_withdrawn, %{}}
        state == :hidden -> {:hidden, %{}}
        state == :public -> {:confirmed, Subs.resource_proof(match, eligibility)}
      end

    notice = %{
      recipient_id: match.recipient_id,
      match_ref: match.match_ref,
      actor_id: fact.actor_id,
      scope: {:binding, fact.scope_ref},
      occurred_at: fact.occurred_at,
      target_ref: fact.target_ref,
      source: {:resource_change, fact.resource_occurrence, evidence},
      proof: proof
    }

    project(notice, proof, state)
  end

  defp project(notice, :subscription_withdrawn, state) do
    history_visible = state == :public

    Messaging.record_solution_notice_in_transaction(
      Map.put(notice, :history_visible, history_visible)
    )
  end

  defp project(notice, proof, _) do
    case Messaging.record_solution_notice_in_transaction(notice) do
      {:ok, :unavailable} when proof == :hidden -> {:error, :temporarily_hidden}
      result -> result
    end
  end

  defp valid_action?(action, "comment.accept_solution") do
    action in [:solution_accepted, :solution_replaced]
  end

  defp valid_action?(:solution_revoked, command) do
    command in ["comment.revoke_solution", "comment.delete"]
  end

  defp valid_action?(_, _), do: false
end
