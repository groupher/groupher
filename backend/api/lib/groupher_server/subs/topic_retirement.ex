defmodule GroupherServer.Subs.TopicRetirement do
  @moduledoc """
  字段永久下线时按社区域分批结束旧条件，保留原谓词与已确认历史。

      Search 权威声明 -> 域锁 -> 条件及渠道 -> 原理由重查
  """

  import Ecto.Query
  alias GroupherServer.{Repo, Subs}
  alias Subs.Model.{Condition, ConditionChannel, RuleDomain, Subscription}

  @doc "每页最多 32 条。任务中断时按同一游标重试，已结束条件不会再次变更。"
  def retire_page(ref, cursor)
      when is_binary(ref) and ref != "" and is_integer(cursor) and cursor >= 0 do
    if Subs.Config.topics_enabled?() do
      Repo.transact_result(fn ->
        with %RuleDomain{} = domain <-
               Repo.one(
                 from(d in RuleDomain,
                   where: d.community_ref == ^ref and is_nil(d.retired_at),
                   lock: "FOR UPDATE"
                 )
               ) do
          process_page(domain, cursor)
        else
          nil -> {:error, :rule_domain_unverified}
        end
      end)
    else
      {:error, :subs_disabled}
    end
  end

  def retire_page(_, _), do: {:error, :invalid_subscription_request}

  defp process_page(domain, cursor) do
    limit = Subs.TopicRules.batch_limit()

    rows =
      Repo.all(
        from(c in Condition,
          where: c.community_ref == ^domain.community_ref and c.option_type == :post_topic,
          where: c.id > ^cursor and is_nil(c.ended_at_boundary),
          order_by: c.id,
          limit: ^(limit + 1)
        )
      )

    {page, remaining} = Enum.split(rows, limit)
    next = if remaining != [], do: List.last(page).id
    retired = Enum.filter(page, &(Subs.TopicRules.field_status(&1.topic_query) == :retired))

    with {:ok, _} <- close_page(domain, retired) do
      {:ok, %{next: next, checked: length(page), retired: length(retired)}}
    end
  end

  defp close_page(_, []), do: {:ok, :unchanged}

  defp close_page(domain, conditions) do
    boundary = domain.boundary + 1

    with {:ok, _} <- Repo.update(Ecto.Changeset.change(domain, boundary: boundary)) do
      Enum.reduce_while(conditions, {:ok, :updated}, fn condition, acc ->
        case close_condition(condition, boundary) do
          {:ok, _} -> {:cont, acc}
          {:error, _} = error -> {:halt, error}
        end
      end)
    end
  end

  defp close_condition(condition, boundary) do
    changes = [
      active_from_boundary: nil,
      ended_at_boundary: boundary,
      topic_disabled_at: DateTime.utc_now(:second)
    ]

    with {:ok, _} <- Repo.update(Ecto.Changeset.change(condition, changes)),
         {count, _} when count in 1..2 <-
           Repo.update_all(from(ch in ConditionChannel, where: ch.condition_id == ^condition.id),
             set: [enabled_from_boundary: nil]
           ),
         {:ok, subscription} <- advance_parent(condition, boundary) do
      result = %{condition_id: condition.id, subscription_id: subscription.id, boundary: boundary}

      Subs.TopicEvents.choice_changed(
        :cancel,
        condition.community_ref,
        subscription.user_id,
        result,
        Ecto.UUID.generate()
      )
    else
      {:error, _} = error -> error
      _ -> {:error, :topic_source_unverified}
    end
  end

  defp advance_parent(condition, boundary) do
    parent = Repo.get!(Subscription, condition.subscription_id)

    active =
      Repo.exists?(
        from(c in Condition,
          where: c.subscription_id == ^parent.id and is_nil(c.ended_at_boundary)
        )
      )

    changes = [
      revision: parent.revision + 1,
      cancelled_at_boundary: if(active, do: nil, else: boundary)
    ]

    Repo.update(Ecto.Changeset.change(parent, changes))
  end
end
