defmodule GroupherServer.Subs.Persist do
  @moduledoc """
  规则域与本人选项的唯一写入方。写入只在已准入命令的 change 阶段执行。

      命令变更 -> 域锁 -> 本人区间 -> 原子提交
  """

  import Ecto.Changeset, only: [change: 1, check_constraint: 3]
  import Ecto.Query

  alias GroupherServer.{CommandPipeline, Repo, Subs}
  alias CommandPipeline.StageContext
  alias Subs.Query
  alias Subs.Model.{Condition, ConditionChannel, RuleDomain, Subscription}

  @doc "在首次社区创建时登记域，禁止补建历史范围。"
  def initialize(ref, enabled) do
    with {:ok, :pass} <- command_stage() do
      Repo.insert(%RuleDomain{
        community_ref: ref,
        post_enabled_from_boundary: if(enabled, do: 0)
      })
    end
  end

  @doc "锁定域并执行模块变更。开关变化不逐人改写。"
  def change_module(ref, operation_ref, update) do
    with {:ok, domain} <- lock_domain(ref),
         {:ok, result, enabled} <- update.(),
         {:ok, updated} <- update_module(domain, enabled),
         {:ok, _} <- Subs.MatchRechecks.module_changed(domain, updated, operation_ref) do
      {:ok, result}
    end
  end

  @doc "成员实例终止时关闭本人在原社区的全部条件和渠道。"
  def revoke_member(ref, user_id, member_id, operation_ref) do
    with {:ok, domain} <- lock_domain(ref),
         boundary = domain.boundary + 1,
         ids = active_relationships(ref, user_id),
         {:ok, _} <- close_relationships(ids, boundary),
         {:ok, _} <- Repo.update(Ecto.Changeset.change(domain, boundary: boundary)),
         {:ok, _} <- Subs.MatchRechecks.member_revoked(member_id, operation_ref) do
      Query.count(ref)
    end
  end

  defp active_relationships(ref, user_id) do
    Repo.all(
      from(s in Subscription,
        where:
          s.community_ref == ^ref and s.user_id == ^user_id and is_nil(s.cancelled_at_boundary),
        select: s.id
      )
    )
  end

  defp close_relationships(ids, boundary) do
    conditions =
      from(c in Condition, where: c.subscription_id in ^ids and is_nil(c.ended_at_boundary))

    channels =
      from(ch in ConditionChannel,
        where: ch.condition_id in subquery(from(c in conditions, select: c.id))
      )

    Repo.update_all(channels, set: [enabled_from_boundary: nil])
    Repo.update_all(conditions, set: [ended_at_boundary: boundary, active_from_boundary: nil])

    Repo.update_all(from(s in Subscription, where: s.id in ^ids),
      set: [cancelled_at_boundary: boundary],
      inc: [revision: 1]
    )

    {:ok, :closed}
  end

  @doc "锁后重读本人修订，原子保存关系、条件、渠道与域边界。"
  def change(ref, user_id, params) do
    change_choice(ref, user_id, %{scope: 0, target: nil, option: :post_publication}, params)
  end

  @doc "只在本人命令变更阶段写入已校验的原 Post 范围和单项选择。"
  def change_post(ref, user_id, %{scope: scope, option: option} = resource, params)
      when is_integer(scope) and scope > 0 and
             option in [
               :post_comment,
               :post_solution,
               :ticket_activity,
               :doc_release,
               :post_reference
             ] do
    change_choice(ref, user_id, resource, params)
  end

  @doc "同一域锁下核验本人的话题关系、修订、限额与独立条件。"
  def change_topic(ref, user_id, params) do
    with true <- Subs.Config.topics_enabled?(),
         {:ok, domain} <- lock_domain(ref),
         {:ok, rows} <- Query.topics(ref, user_id),
         {:ok, current} <- topic_current(rows, params),
         boundary = domain.boundary + 1,
         {:ok, identity} <- topic_selection(domain, user_id, rows, current, params, boundary),
         {:ok, _} <- Repo.update(Ecto.Changeset.change(domain, boundary: boundary)) do
      {:ok, Map.put(identity, :boundary, boundary)}
    else
      false -> {:error, :subs_disabled}
      {:error, _} = error -> error
    end
  end

  defp topic_current([], %{action: :select, subscription_id: 0, revision: 0}), do: {:ok, nil}

  defp topic_current(
         [%{subscription_id: id, revision: rev} | _] = rows,
         %{subscription_id: id, revision: rev, action: action, condition_id: condition}
       ) do
    case {action, Enum.find(rows, &(&1.condition_id == condition))} do
      {:select, _} -> {:ok, hd(rows)}
      {_, nil} -> {:error, :stale_subscription}
      {_, current} -> {:ok, current}
    end
  end

  defp topic_current(_, _), do: {:error, :stale_subscription}

  defp insert_topic_condition(condition) do
    changeset =
      condition
      |> change()
      |> check_constraint(:topic_query, name: :subs_topic_query_size)

    case Repo.insert(changeset, mode: :savepoint) do
      {:error, %{errors: [topic_query: {_, [constraint: :check, constraint_name: _]}]}} ->
        {:error, :budget_exceeded}

      result ->
        result
    end
  end

  defp topic_selection(%{post_enabled_from_boundary: nil}, _, _, _, %{action: action}, _)
       when action in [:select, :resume, :enable_email] do
    {:error, :post_disabled}
  end

  defp topic_selection(domain, user_id, rows, current, %{action: :select, query: query}, boundary) do
    with true <- Subs.TopicRules.room?(rows, domain.community_ref, user_id),
         {:ok, canonical} <- Subs.TopicRules.validate(query, domain.community_ref, user_id),
         digest = :crypto.hash(:sha256, canonical),
         false <- Enum.any?(rows, &(&1.topic_digest == digest)),
         {:ok, subscription} <- topic_subscription(domain, user_id, current, boundary),
         {:ok, condition} <-
           insert_topic_condition(%Condition{
             subscription_id: subscription.id,
             community_ref: domain.community_ref,
             option_type: :post_topic,
             resource_scope_ref: 0,
             started_at_boundary: boundary,
             active_period: 1,
             active_from_boundary: boundary,
             topic_query: Jason.decode!(canonical),
             topic_digest: digest,
             topic_semantics: Subs.TopicRules.semantics(query)
           }),
         {:ok, _} <- insert_channel(condition, boundary) do
      {:ok,
       %{
         subscription_id: subscription.id,
         revision: subscription.revision,
         condition_id: condition.id
       }}
    else
      false -> {:error, :topic_limit}
      true -> {:error, :duplicate_topic}
      {:error, _} = error -> error
    end
  end

  defp topic_selection(domain, user_id, _, current, %{action: action}, boundary)
       when action in [:enable_email, :disable_email] do
    with {:ok, identity} <- change_selection(domain, user_id, nil, current, action, boundary) do
      {:ok, Map.put(identity, :condition_id, current.condition_id)}
    end
  end

  defp topic_selection(_, _, rows, current, %{action: action}, boundary) do
    parent_action = if action == :cancel and length(rows) > 1, do: :retain, else: action

    with {:ok, attrs} <- interval(current, action, boundary),
         {:ok, _} <- update_condition(current, attrs),
         {:ok, _} <- update_channel(current, action),
         {:ok, _} <- advance_subscription(current, parent_action, boundary) do
      {:ok,
       %{
         subscription_id: current.subscription_id,
         revision: current.revision + 1,
         condition_id: current.condition_id
       }}
    end
  end

  defp topic_subscription(domain, user_id, nil, boundary) do
    Repo.insert(%Subscription{
      community_ref: domain.community_ref,
      user_id: user_id,
      resource_scope_ref: 0,
      option_type: :post_topic,
      revision: 1,
      started_at_boundary: boundary
    })
  end

  defp topic_subscription(_, _, current, boundary) do
    with {:ok, _} <- advance_subscription(current, :retain, boundary) do
      {:ok, %{id: current.subscription_id, revision: current.revision + 1}}
    end
  end

  defp change_choice(ref, user_id, resource, params) do
    with {:ok, domain} <- lock_domain(ref),
         {:ok, current} <- Query.current(ref, user_id, resource.scope, resource.option),
         {:ok, :pass} <- check_revision(current, params),
         boundary = domain.boundary + 1,
         {:ok, identity} <-
           change_selection(domain, user_id, resource, current, params.action, boundary),
         {:ok, _} <- Repo.update(Ecto.Changeset.change(domain, boundary: boundary)) do
      {:ok, Map.put(identity, :boundary, boundary)}
    end
  end

  defp command_stage do
    if Repo.in_transaction?() and StageContext.current() == :change do
      {:ok, :pass}
    else
      {:error, :subscription_command_required}
    end
  end

  @doc "在本人 Post 命令 Gate 阶段先锁域，再锁文章。"
  def lock_post_domain(ref) do
    if Repo.in_transaction?() and StageContext.current() == :gate do
      locked_domain(ref)
    else
      {:error, :subscription_command_required}
    end
  end

  defp lock_domain(ref) do
    with {:ok, :pass} <- command_stage() do
      locked_domain(ref)
    end
  end

  defp locked_domain(ref) do
    query =
      from(d in RuleDomain,
        where: d.community_ref == ^ref and is_nil(d.retired_at),
        lock: "FOR UPDATE"
      )

    case Repo.one(query) do
      nil -> {:error, :rule_domain_unverified}
      domain -> {:ok, domain}
    end
  end

  defp update_module(domain, enabled) do
    case {domain.post_enabled_from_boundary, enabled} do
      {nil, true} ->
        next = domain.boundary + 1

        Repo.update(
          Ecto.Changeset.change(domain,
            boundary: next,
            post_generation: domain.post_generation + 1,
            post_enabled_from_boundary: next
          )
        )

      {start, false} when is_integer(start) ->
        Repo.update(
          Ecto.Changeset.change(domain,
            boundary: domain.boundary + 1,
            post_enabled_from_boundary: nil
          )
        )

      _ ->
        {:ok, domain}
    end
  end

  defp check_revision(nil, %{action: :select, subscription_id: 0, revision: 0}), do: {:ok, :pass}

  defp check_revision(%{subscription_id: id, revision: revision}, %{
         subscription_id: id,
         revision: revision,
         action: action
       })
       when action != :select do
    {:ok, :pass}
  end

  defp check_revision(_, _), do: {:error, :stale_subscription}

  defp change_selection(%{post_enabled_from_boundary: nil}, _, _, _, action, _)
       when action in [:select, :resume, :enable_email] do
    {:error, :post_disabled}
  end

  defp change_selection(domain, user_id, resource, nil, :select, boundary) do
    with {:ok, subscription} <-
           Repo.insert(%Subscription{
             community_ref: domain.community_ref,
             user_id: user_id,
             resource_scope_ref: resource.scope,
             option_type: resource.option,
             revision: 1,
             started_at_boundary: boundary
           }),
         {:ok, condition} <-
           Repo.insert(%Condition{
             subscription_id: subscription.id,
             community_ref: domain.community_ref,
             option_type: resource.option,
             resource_scope_ref: resource.scope,
             target_ref: resource.target,
             started_at_boundary: boundary,
             active_period: 1,
             active_from_boundary: boundary
           }),
         {:ok, _} <- insert_channel(condition, boundary) do
      {:ok, %{subscription_id: subscription.id, revision: subscription.revision}}
    end
  end

  defp change_selection(_domain, _user_id, _resource, current, action, boundary)
       when action in [:enable_email, :disable_email] do
    with {:ok, _} <- change_email(current, action, boundary),
         {:ok, _} <- advance_subscription(current, :retain, boundary) do
      {:ok, %{subscription_id: current.subscription_id, revision: current.revision + 1}}
    end
  end

  defp change_selection(_domain, _user_id, _resource, current, action, boundary) do
    with {:ok, attrs} <- interval(current, action, boundary),
         {:ok, _} <- update_condition(current, attrs),
         {:ok, _} <- update_channel(current, action),
         {:ok, _} <- advance_subscription(current, action, boundary) do
      {:ok, %{subscription_id: current.subscription_id, revision: current.revision + 1}}
    end
  end

  defp change_email(%{condition_start: nil}, :enable_email, _), do: {:error, :subscription_paused}

  defp change_email(current, action, boundary) do
    identity = %{condition_id: current.condition_id, channel_type: :email}

    case {action, Repo.get_by(ConditionChannel, identity)} do
      {:enable_email, nil} ->
        Repo.insert(
          struct!(
            ConditionChannel,
            Map.merge(identity, %{generation: 1, enabled_from_boundary: boundary})
          )
        )

      {:enable_email, %{enabled_from_boundary: nil} = channel} ->
        Repo.update(
          Ecto.Changeset.change(channel,
            generation: channel.generation + 1,
            enabled_from_boundary: boundary
          )
        )

      {:disable_email, %{enabled_from_boundary: start} = channel} when is_integer(start) ->
        Repo.update(Ecto.Changeset.change(channel, enabled_from_boundary: nil))

      _ ->
        {:error, :invalid_channel_change}
    end
  end

  defp insert_channel(condition, boundary) do
    Repo.insert(%ConditionChannel{
      condition_id: condition.id,
      channel_type: :inbox,
      generation: 1,
      enabled_from_boundary: boundary
    })
  end

  defp interval(%{condition_start: start}, :pause, _) when is_integer(start) do
    {:ok, [paused: true, active_from_boundary: nil]}
  end

  defp interval(%{condition_start: nil, active_period: period}, :resume, boundary) do
    {:ok, [paused: false, active_period: period + 1, active_from_boundary: boundary]}
  end

  defp interval(_, :cancel, boundary) do
    {:ok, [ended_at_boundary: boundary, active_from_boundary: nil]}
  end

  defp interval(_, _, _), do: {:error, :invalid_interval_change}

  defp update_condition(current, attrs) do
    query =
      from(c in Condition, where: c.id == ^current.condition_id and is_nil(c.ended_at_boundary))

    update_one(query, attrs)
  end

  defp update_channel(current, :cancel) do
    query =
      from(c in ConditionChannel,
        where: c.condition_id == ^current.condition_id and c.channel_type == :inbox
      )

    update_one(query, enabled_from_boundary: nil)
  end

  defp update_channel(_, _), do: {:ok, :unchanged}

  defp advance_subscription(current, action, boundary) do
    query =
      from(s in Subscription,
        where:
          s.id == ^current.subscription_id and s.revision == ^current.revision and
            is_nil(s.cancelled_at_boundary)
      )

    attrs = [revision: current.revision + 1]
    attrs = if action == :cancel, do: [cancelled_at_boundary: boundary] ++ attrs, else: attrs
    update_one(query, attrs)
  end

  defp update_one(query, attrs) do
    case Repo.update_all(query, set: attrs) do
      {1, _} -> {:ok, :updated}
      _ -> {:error, :stale_subscription}
    end
  end
end
