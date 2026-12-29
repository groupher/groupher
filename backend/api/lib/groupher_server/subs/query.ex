defmodule GroupherServer.Subs.Query do
  @moduledoc """
  仅查询原社区、本人和未结束条件，保留独立域与渠道生效起点。

      本人读权限 -> Query -> 当前条件和渠道
  """

  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Repo, Subs}
  alias Accounts.Model.User
  alias CMS.Model.Community
  alias Helper.ORM
  alias Helper.ORM.Pagi.Order
  alias Subs.Model.{Condition, ConditionChannel, RuleDomain, Subscription}

  @doc "始终在当前 Gate 下核验本人读权限，重放也经此入口。"
  def current_for_actor(community, %User{id: id} = actor) when is_integer(id) and id > 0 do
    with true <- Subs.Config.enabled?(),
         {:ok, canonical} <- CMS.check_resource_access(actor, :read, community) do
      current(canonical.ref, id)
    else
      false -> {:error, :subs_disabled}
      {:error, _} = error -> error
    end
  end

  def current_for_actor(_, _), do: {:error, :invalid_subscription_request}

  @doc "只返回请求社区当前连续绑定上的本人选项。"
  def post_choice(%{thread: thread} = article, %User{} = actor, option)
      when (thread == :post and option in [:post_comment, :post_solution, :post_reference]) or
             (thread == :ticket and option == :ticket_activity) or
             (thread == :doc and option == :doc_release) do
    with true <- Subs.Config.resource_enabled?(),
         {:ok, %{scope_ref: _} = fact} <- CMS.post_subscription_scope(article, actor),
         true <-
           is_nil(Map.get(fact, :private_boundary)) or
             option in [:post_comment, :post_solution, :doc_release, :post_reference],
         {:ok, selected} <- current(fact.community_ref, actor.id, fact.scope_ref, option) do
      {:ok, %{scope_ref: fact.scope_ref, current: selected}}
    else
      false -> {:ok, nil}
      {:error, _} = error -> error
    end
  end

  @doc "只提供当前可读社区中已建域的站内选项。"
  def choice(community, %User{id: id} = actor) do
    with true <- Subs.Config.enabled?(),
         {:ok, canonical} <- CMS.check_resource_access(actor, :read, community),
         {:ok, domain} <- domain(canonical.ref),
         {:ok, selected} <- current(canonical.ref, id) do
      available = not is_nil(domain.post_enabled_from_boundary)

      {:ok,
       %{
         post_available: available,
         topic_available: available and Subs.Config.topics_enabled?(),
         current: selected
       }}
    else
      false -> {:ok, nil}
      {:error, :subs_domain_unavailable} -> {:ok, nil}
      {:error, _} = error -> error
    end
  end

  @doc "分页仅返回本人仍有权查看的社区，暂停保留关系。"
  def page_own(%User{id: id}, pagi) do
    if Subs.Config.enabled?() do
      query =
        from(c in CMS.communities_public_query(),
          where: c.ref in subquery(from(r in subquery(own_refs(id)), select: r.community_ref))
        )

      ORM.pagi(query, pagi,
        for: Community,
        order: %Order{
          fields: [:inserted_at, :id],
          directions: [:desc, :desc],
          cursor_fields: [:inserted_at, :id]
        },
        surface: "subs.own_communities",
        query_fingerprint: Base.encode64(:erlang.term_to_binary(id))
      )
    else
      {:error, :subs_disabled}
    end
  end

  @doc "读取本人原社区的有效话题，暂停条件仍占额度。"
  def current_topics(site, %User{id: user_id} = actor) do
    with true <- Subs.Config.topics_enabled?(),
         {:ok, canonical} <- CMS.check_resource_access(actor, :read, site) do
      topics(canonical.ref, user_id)
    else
      false -> {:error, :subs_disabled}
      {:error, _} = error -> error
    end
  end

  def topics(ref, user_id) do
    query =
      from(s in Subscription,
        join: c in Condition,
        on: c.subscription_id == s.id and c.community_ref == s.community_ref,
        join: ch in ConditionChannel,
        on: ch.condition_id == c.id and ch.channel_type == :inbox,
        left_join: email in ConditionChannel,
        on: email.condition_id == c.id and email.channel_type == :email,
        where: s.community_ref == ^ref and s.user_id == ^user_id and s.option_type == :post_topic,
        where: s.resource_scope_ref == 0 and is_nil(s.cancelled_at_boundary),
        where: c.option_type == :post_topic and is_nil(c.ended_at_boundary),
        order_by: c.id,
        limit: ^(Subs.TopicRules.rule_limit() + 1),
        select: %{
          community: s.community_ref,
          recipient: s.user_id,
          subscription_id: s.id,
          condition_id: c.id,
          revision: s.revision,
          condition_start: c.active_from_boundary,
          channel_start: ch.enabled_from_boundary,
          active_period: c.active_period,
          channel_generation: ch.generation,
          ended_at_boundary: c.ended_at_boundary,
          paused: c.paused,
          email_enabled: not is_nil(email.enabled_from_boundary),
          topic_query: c.topic_query,
          topic_digest: c.topic_digest,
          topic_semantics: c.topic_semantics
        }
      )

    with {:ok, proof} <- CMS.private_membership_context_by_ref(ref, user_id) do
      member_id = if proof == :public, do: nil, else: proof.member_id
      {:ok, Repo.all(select_merge(query, [], %{member_id: type(^member_id, :integer)}))}
    end
  end

  @doc "只在隔离域按稳定引用读取未取消关系。"
  def subscribers(ref) do
    with true <- Subs.Config.enabled?(),
         {:ok, _} <- domain(ref) do
      {:ok,
       from(s in Subscription,
         where:
           s.community_ref == ^ref and s.resource_scope_ref == 0 and
             s.option_type == :post_publication and
             is_nil(s.cancelled_at_boundary),
         select: s.user_id
       )}
    else
      false -> {:error, :subs_disabled}
      {:error, _} = error -> error
    end
  end

  @doc "批量读回本人关系，不向公开缓存写入。"
  def memberships(refs, id) do
    if Subs.Config.enabled?() do
      query = from(ref in subquery(own_refs(id)), where: ref.community_ref in ^refs)
      {:ok, MapSet.new(Repo.all(query), & &1.community_ref)}
    else
      {:error, :subs_disabled}
    end
  end

  defp own_refs(id) do
    from(s in Subscription,
      join: d in RuleDomain,
      on: d.community_ref == s.community_ref,
      where:
        s.user_id == ^id and s.resource_scope_ref == 0 and s.option_type == :post_publication and
          is_nil(s.cancelled_at_boundary) and
          is_nil(d.retired_at),
      select: %{community_ref: s.community_ref}
    )
  end

  defp domain(ref) do
    case Repo.get(RuleDomain, ref) do
      %RuleDomain{retired_at: nil} = domain -> {:ok, domain}
      _ -> {:error, :subs_domain_unavailable}
    end
  end

  @doc "返回本人当前条件，未选择时返回 nil。"
  def current(community_ref, user_id) do
    current(community_ref, user_id, 0, :post_publication)
  end

  @doc "按原逻辑绑定与选项读取本人关系，社区关系仅使用零范围。"
  def current(community_ref, user_id, scope, option) do
    query =
      from(d in RuleDomain,
        join: s in Subscription,
        on: s.community_ref == d.community_ref,
        join: c in Condition,
        on: c.subscription_id == s.id and c.community_ref == d.community_ref,
        join: ch in ConditionChannel,
        on: ch.condition_id == c.id,
        left_join: email in ConditionChannel,
        on: email.condition_id == c.id and email.channel_type == :email,
        where: d.community_ref == ^community_ref and is_nil(d.retired_at),
        where: s.user_id == ^user_id and is_nil(s.cancelled_at_boundary),
        where:
          c.resource_scope_ref == ^scope and c.option_type == ^option and
            is_nil(c.ended_at_boundary),
        where: ch.channel_type == :inbox,
        select: %{
          community_ref: d.community_ref,
          subscription_id: s.id,
          revision: s.revision,
          condition_id: c.id,
          active_period: c.active_period,
          channel_generation: ch.generation,
          boundary: d.boundary,
          post_generation: d.post_generation,
          module_start: d.post_enabled_from_boundary,
          condition_start: c.active_from_boundary,
          email_enabled: not is_nil(email.enabled_from_boundary),
          channel_start: ch.enabled_from_boundary
        }
      )

    {:ok, Repo.one(query)}
  end

  @doc "在共享域锁内，按条件 ID 读取仍覆盖原发生的有界站内候选。"
  def post_candidates(fact, after_id, limit) do
    candidates(fact, after_id, limit, :post_publication, 0)
  end

  @doc "单个真实来源已限定原目标和逻辑范围，续页只需条件 ID。"
  def resource_candidates(fact, after_id, limit) do
    candidates(fact, after_id, limit, fact.option_type, fact.scope_ref)
  end

  @doc "原首发事实下按条件 ID 读取话题，额外一条只用于续页判断。"
  def topic_candidates(fact, after_id) do
    candidates(fact, after_id, Subs.TopicRules.batch_limit() + 1, :post_topic, 0)
  end

  defp candidates(fact, after_id, limit, option, scope) do
    boundary = fact.rule_boundary

    query =
      from(c in Condition,
        join: s in Subscription,
        on: s.id == c.subscription_id and s.community_ref == c.community_ref,
        join: ch in ConditionChannel,
        on: ch.condition_id == c.id and ch.channel_type == :inbox,
        join: recipient in User,
        on: recipient.id == s.user_id,
        where: c.community_ref == ^fact.community_ref and c.option_type == ^option,
        where:
          c.resource_scope_ref == ^scope and
            (c.resource_scope_ref == 0 or c.target_ref == ^fact.target_ref),
        where: c.id > ^after_id and is_nil(c.ended_at_boundary),
        where: is_nil(s.cancelled_at_boundary) and s.started_at_boundary <= ^boundary,
        where:
          not is_nil(c.active_from_boundary) and c.active_from_boundary <= ^boundary and
            ch.enabled_from_boundary <= ^boundary,
        order_by: c.id,
        limit: ^limit,
        select: %{
          recipient_id: recipient.id,
          subscription_id: s.id,
          subscription_revision: s.revision,
          condition_id: c.id,
          active_period: c.active_period,
          channel_generation: ch.generation,
          condition_start: c.active_from_boundary,
          channel_start: ch.enabled_from_boundary
        }
      )

    query =
      if option in [:ticket_activity, :doc_release, :post_reference] do
        where(query, [c, s], s.user_id != ^fact.actor_id)
      else
        query
      end

    query =
      if option == :post_topic do
        select_merge(query, [c], %{
          id: c.id,
          topic_query: c.topic_query,
          topic_digest: c.topic_digest,
          topic_semantics: c.topic_semantics
        })
      else
        query
      end

    {:ok, Repo.all(member_candidates(query, fact))}
  end

  defp member_candidates(query, %{community_id: site_id, private_boundary: boundary})
       when is_integer(boundary) and boundary > 0 do
    members = CMS.private_membership_candidates(site_id, boundary)

    from([c, s] in query,
      join: m in subquery(members),
      on: m.recipient_id == s.user_id,
      select_merge: %{member_id: m.member_id, private_boundary: type(^boundary, :integer)}
    )
  end

  defp member_candidates(query, _) do
    select_merge(query, [], %{member_id: nil, private_boundary: nil})
  end

  @doc "按稳定社区引用排序取得完整共享边界，调用者已经持有社区准入。"
  def boundaries(refs) when is_list(refs) do
    refs = Enum.uniq(refs)

    with {:ok, boundaries} <- available_boundaries(refs) do
      if map_size(boundaries) == length(refs) do
        {:ok, boundaries}
      else
        {:error, :rule_domain_unverified}
      end
    end
  end

  @doc "按稳定社区引用排序锁定仍有规则域的社区；缺失社区不提供资格证据。"
  def available_boundaries(refs) when is_list(refs) do
    if Repo.in_transaction?() do
      rows =
        Repo.all(
          from(d in RuleDomain,
            where: d.community_ref in ^refs and is_nil(d.retired_at),
            order_by: d.community_ref,
            lock: "FOR SHARE",
            select:
              map(d, [:community_ref, :boundary, :post_generation, :post_enabled_from_boundary])
          )
        )

      {:ok, Map.new(rows, &{&1.community_ref, &1})}
    else
      {:error, :transaction_required}
    end
  end

  @doc "投影只计未取消关系。暂停仍计入。"
  def count(community_ref) do
    query =
      from(s in Subscription,
        where:
          s.community_ref == ^community_ref and s.resource_scope_ref == 0 and
            s.option_type == :post_publication and
            is_nil(s.cancelled_at_boundary)
      )

    {:ok, Repo.aggregate(query, :count)}
  end
end
