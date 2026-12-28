defmodule GroupherServer.Subs.EmailAuthorization do
  @moduledoc """
  在原 Match 和本人连续选择上复核邮件渠道。邮件起点必须早于或等于原规则边界。
  """

  import Ecto.Query

  alias GroupherServer.{CMS, EventHub, Repo, Subs}
  alias CMS.Articles.{PostPublicationJoint, PostPublicationScan}
  alias GroupherServer.Subs.Model.{Condition, ConditionChannel, Match, RuleDomain, Subscription}

  @doc "发送前先锁定原来源，再核验本人条件和连续邮件渠道。"
  def delivery(match_ref, recipient_id) do
    with true <- Repo.in_transaction?() and Subs.Config.publication_enabled?(),
         %Match{recipient_id: ^recipient_id} = match <- Repo.get(Match, match_ref),
         {:ok, :eligible} <- visible(match) do
      verify(match_ref, recipient_id)
    else
      {:error, _} = error -> error
      _ -> {:error, :email_not_authorized}
    end
  end

  defp visible(%Match{authorization_type: :public_post_resource} = match) do
    Subs.ResourceEvents.delivery_eligibility(match)
  end

  defp visible(%Match{authorization_type: :public_post_topic} = match) do
    Subs.TopicMatches.verify_delivery(match)
  end

  defp visible(%Match{} = match) do
    with {:ok, root} <-
           EventHub.source_event(
             PostPublicationJoint.registry!(),
             match.source_event_id,
             :post_first_visible,
             1
           ),
         {:ok, fact, domain} <- PostPublicationScan.locked_source(root) do
      case match.authorization_type do
        :public_post -> Subs.Persist.Matches.verify_delivery(match, fact, domain)
        :public_post_topic -> Subs.TopicMatches.recovery_eligibility(match, fact, domain)
      end
    end
  end


  @doc "只在首次插入 Match 时冻结原账户渠道，重放不补录。"
  def freeze(match) do
    case verify(match.match_ref, match.recipient_id) do
      {:ok, _} ->
        GroupherServer.Messaging.freeze_email_source_in_transaction(match.recipient_id, source(match))

      {:error, :email_not_authorized} ->
        {:ok, :disabled}

      {:error, _} = error ->
        error
    end
  end

  @doc "同一原发生与本人条件均连续时才投影邮件依据。"
  def channel(match, true) do
    with {:ok, _} <- verify(match.match_ref, match.recipient_id),
         {:ok, proof} <-
           GroupherServer.Messaging.email_source_channel_in_transaction(match.recipient_id, source(match)) do
      proof
    else
      {:error, :email_not_authorized} -> nil
      {:error, reason} -> raise ArgumentError, "订阅邮件授权取证失败：#{inspect(reason)}"
    end
  end

  def channel(_, false), do: nil

  defp source(match), do: {:subscription, match.match_ref, match.scope_ref}
  @doc "调用方在同一事务中核对原代次、资源权限和账号偏好。"
  def verify(match_ref, recipient_id) do
    if Repo.in_transaction?() do
      query =
        from(m in Match,
          join: s in Subscription,
          on: s.id == m.subscription_id and s.user_id == m.recipient_id,
          join: c in Condition,
          on: c.id == m.condition_id and c.subscription_id == s.id,
          join: d in RuleDomain,
          on: d.community_ref == m.community_ref,
          join: ch in ConditionChannel,
          on: ch.condition_id == c.id and ch.channel_type == :email,
          where: m.match_ref == ^match_ref and m.recipient_id == ^recipient_id,
          where: s.community_ref == m.community_ref and c.community_ref == m.community_ref,
          where:
            c.option_type == m.condition_option_type and
              c.resource_scope_ref == m.resource_scope_ref,
          where: is_nil(s.cancelled_at_boundary) and is_nil(c.ended_at_boundary),
          where: not c.paused and c.active_period == m.active_period,
          where:
            c.active_from_boundary == m.condition_start and
              c.active_from_boundary <= m.rule_boundary,
          where: is_nil(d.retired_at) and d.post_generation == m.post_generation,
          where: d.post_enabled_from_boundary == m.post_enabled_from_boundary,
          where:
            d.post_enabled_from_boundary <= m.rule_boundary and m.rule_boundary <= d.boundary,
          where: ch.enabled_from_boundary <= m.rule_boundary,
          lock: "FOR SHARE",
          select: map(ch, [:condition_id, :generation, :enabled_from_boundary])
        )

      case Repo.one(query) do
        nil -> {:error, :email_not_authorized}
        proof -> {:ok, proof}
      end
    else
      {:error, :transaction_required}
    end
  end
end
