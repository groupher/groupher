defmodule GroupherServer.Subs.Query do
  @moduledoc """
  仅查询原社区、本人和未结束条件，保留独立域与渠道生效起点。

      本人读权限 -> Query -> 当前条件和渠道
  """

  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Repo, Subs}
  alias Accounts.Model.User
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

  @doc "返回本人当前条件，未选择时返回 nil。"
  def current(community_ref, user_id) do
    query =
      from(d in RuleDomain,
        join: s in Subscription,
        on: s.community_ref == d.community_ref,
        join: c in Condition,
        on: c.subscription_id == s.id and c.community_ref == d.community_ref,
        join: ch in ConditionChannel,
        on: ch.condition_id == c.id,
        where: d.community_ref == ^community_ref and is_nil(d.retired_at),
        where: s.user_id == ^user_id and is_nil(s.cancelled_at_boundary),
        where: c.option_type == :post_publication and is_nil(c.ended_at_boundary),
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
          channel_start: ch.enabled_from_boundary
        }
      )

    {:ok, Repo.one(query)}
  end

  @doc "在共享域锁内，按条件 ID 读取仍覆盖原发生的有界站内候选。"
  def post_candidates(fact, after_id, limit) do
    boundary = fact.rule_boundary

    query =
      from(c in Condition,
        join: s in Subscription,
        on: s.id == c.subscription_id and s.community_ref == c.community_ref,
        join: ch in ConditionChannel,
        on: ch.condition_id == c.id and ch.channel_type == :inbox,
        join: recipient in User,
        on: recipient.id == s.user_id,
        where: c.community_ref == ^fact.community_ref and c.option_type == :post_publication,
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

    {:ok, Repo.all(query)}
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
        where: s.community_ref == ^community_ref and is_nil(s.cancelled_at_boundary)
      )

    {:ok, Repo.aggregate(query, :count)}
  end
end
