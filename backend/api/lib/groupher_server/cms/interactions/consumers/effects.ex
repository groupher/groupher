defmodule GroupherServer.CMS.Interactions.Consumers.Effects do
  @moduledoc """
  按角色批量领取互动副作用，逻辑效果、邮箱投影和实际待办确认原子提交。
  失败批次拆分隔离，邮箱缓存提交后失效。

      Ticket / Achievement / Notification Todo -> owning effect -> confirmation
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Repo}
  alias Accounts.Model.User
  alias CMS.Interactions.InboxAccess
  alias CMS.Interactions.Model.{CollectCredit, InteractionEvent}
  alias CMS.Outbox.{InteractionQueue, InteractionWork}

  @doc "运行有界副作用批次，坏目标不阻断其他效果。"
  def run(role) when role in [:ticket, :achievement, :notification] do
    consumer = Atom.to_string(role)
    batch_size = if role == :ticket, do: 500, else: 200
    group_batch_size = if role == :notification, do: 16, else: 8

    with {:ok, claims} <- InteractionWork.take(:todo, consumer, 500, batch_size) do
      work = group(role, claims)

      {:ok,
       work |> Enum.chunk_every(group_batch_size) |> Enum.flat_map(&consume_groups(role, &1))}
    end
  end

  defp group(:ticket, []), do: []
  defp group(:ticket, claims), do: [claims]

  defp group(:achievement, claims) do
    ids = Enum.map(claims, & &1.event_id)
    events = Repo.all(from(e in InteractionEvent, where: e.id in ^ids)) |> Map.new(&{&1.id, &1})

    claims
    |> Enum.group_by(fn claim ->
      case Map.get(events, claim.event_id) do
        %InteractionEvent{type: :upvote, author_user_ref: recipient} -> {:upvote, recipient}
        %InteractionEvent{type: :collect, fact_ref: fact_ref} -> {:collect, fact_ref}
        _ -> {:individual, claim.id}
      end
    end)
    |> Map.values()
  end

  defp group(:notification, claims) do
    ids = Enum.map(claims, & &1.event_id)
    events = Repo.all(from(e in InteractionEvent, where: e.id in ^ids)) |> Map.new(&{&1.id, &1})

    claims
    |> Enum.group_by(fn claim ->
      case Map.get(events, claim.event_id) do
        %InteractionEvent{type: :collect} = event ->
          {:collect, event.article_ref, event.identity_ref, event.author_user_ref}

        %InteractionEvent{type: :upvote, action: :add} = event ->
          {:upvote, event.target_type, event.stable_target_ref, event.author_user_ref,
           event.binding_ref, event.community_ref}

        _ ->
          {:individual, claim.id}
      end
    end)
    |> Map.values()
  end

  # Bound the transaction by logical effect groups. Lock identities and claims
  # in the same order as single-group delivery, then confirm exact groups once.
  defp consume_groups(role, [group]), do: [consume(role, group)]

  defp consume_groups(role, groups) do
    claims = List.flatten(groups)

    result =
      try do
        Repo.transact_result(fn ->
          lock_effect_identities(claims, role)

          with {:ok, current} <- InteractionQueue.lock_batch(claims),
               {:ok, outcomes} <- deliver_groups(role, groups, current),
               {:ok, _} <- confirm_groups(current, outcomes) do
            {:ok, Enum.reverse(outcomes) |> Enum.map(&elem(&1, 1))}
          end
        end)
      rescue
        _error in [Postgrex.Error, DBConnection.ConnectionError] ->
          {:error, :interaction_effect_sql_failure}
      end

    case result do
      {:ok, outcomes} ->
        outcomes

      {:error, _reason} ->
        {left, right} = Enum.split(groups, div(length(groups), 2))
        consume_groups(role, left) ++ consume_groups(role, right)
    end
  end

  defp deliver_groups(role, groups, current) do
    by_id = Map.new(current, &{&1.id, &1})
    ids = Enum.map(current, & &1.event_id)

    events =
      Repo.all(
        from(e in InteractionEvent, where: e.id in ^ids, order_by: e.id, lock: "FOR SHARE")
      )

    if length(events) == length(current) do
      sources = Map.new(events, &{&1.id, &1})

      Enum.reduce_while(groups, {:ok, []}, fn group, {:ok, outcomes} ->
        locked = group |> Enum.map(&Map.fetch!(by_id, &1.id)) |> Enum.sort_by(& &1.id)
        inputs = Enum.map(locked, &Map.fetch!(sources, &1.event_id))

        case deliver_event_group(role, inputs) do
          {:ok, outcome} -> {:cont, {:ok, [{locked, outcome} | outcomes]}}
          {:error, _} = error -> {:halt, error}
        end
      end)
    else
      {:error, :interaction_effect_source_missing}
    end
  end

  defp confirm_groups(current, outcomes) do
    {terminated, delivered} =
      Enum.split_with(outcomes, fn {_claims, outcome} -> outcome == :terminated end)

    InteractionWork.complete_locked(
      current,
      Enum.flat_map(delivered, &elem(&1, 0)),
      Enum.flat_map(terminated, &elem(&1, 0))
    )
  end

  defp consume(role, claims) do
    result =
      try do
        Repo.transact_result(fn ->
          lock_effect_identities(claims, role)

          with {:ok, current} <- InteractionQueue.lock_batch(claims),
               {:ok, outcome} <- deliver_claims(role, current),
               {:ok, _} <- confirm_groups(current, [{current, outcome}]) do
            {:ok, outcome}
          end
        end)
      rescue
        _error in [Postgrex.Error, DBConnection.ConnectionError] ->
          {:error, :interaction_effect_sql_failure}
      end

    case result do
      {:ok, outcome} ->
        outcome

      {:error, _reason} when length(claims) > 1 ->
        {left, right} = Enum.split(claims, div(length(claims), 2))
        [consume(role, left), consume(role, right)]

      {:error, reason} ->
        Enum.map(claims, &InteractionQueue.fail(&1, reason))
    end
  end

  defp lock_effect_identities(claims, role) do
    ids = Enum.map(claims, & &1.event_id)

    sources = Repo.all(from(e in InteractionEvent, where: e.id in ^ids))
    actors = Enum.flat_map(sources, fn event -> [event.identity_ref, event.author_user_ref] end)

    collect_facts =
      for event <- sources, role == :achievement and event.type == :collect, do: event.fact_ref

    recipients =
      if collect_facts == [],
        do: [],
        else:
          Repo.all(
            from(e in InteractionEvent,
              where: e.fact_ref in ^collect_facts and e.type == :collect and e.action == :add,
              select: e.author_user_ref
            )
          )

    users = Enum.uniq(Enum.reject(actors ++ recipients, &is_nil/1))

    identities = from(u in User, where: u.id in ^users, order_by: u.id, select: u.id)

    if role in [:achievement, :notification] do
      Repo.all(from(u in identities, lock: "FOR NO KEY UPDATE"))
    else
      Repo.all(from(u in identities, lock: "FOR KEY SHARE"))
    end
  end

  defp deliver_claims(:ticket, claims) do
    ids = Enum.map(claims, & &1.event_id)

    events =
      Repo.all(
        from(e in InteractionEvent, where: e.id in ^ids, order_by: e.id, lock: "FOR SHARE")
      )

    if length(events) == length(claims) do
      CMS.Tickets.InteractionIntents.source_changes(events)
    else
      {:error, :interaction_ticket_source_missing}
    end
  end

  defp deliver_claims(role, claims) when length(claims) > 1 do
    ids = Enum.map(claims, & &1.event_id)

    events =
      Repo.all(
        from(e in InteractionEvent, where: e.id in ^ids, order_by: e.id, lock: "FOR SHARE")
      )

    if length(events) == length(claims) do
      sources = Map.new(events, &{&1.id, &1})
      deliver_event_group(role, Enum.map(claims, &Map.fetch!(sources, &1.event_id)))
    else
      {:error, :interaction_effect_source_missing}
    end
  end

  defp deliver_claims(role, claims) do
    with {:ok, event} <- source(hd(claims)), do: deliver_event_group(role, [event])
  end

  defp deliver_event_group(:achievement, [%InteractionEvent{type: :collect} = event | _] = events) do
    if Enum.all?(events, &(&1.type == :collect and &1.fact_ref == event.fact_ref)) do
      removed = Enum.find(events, &(&1.action == :remove))
      collect_credit(removed || event)
    else
      {:error, :interaction_achievement_group_mismatch}
    end
  end

  defp deliver_event_group(:achievement, events) when length(events) > 1 do
    deliver_upvote_achievements(events)
  end

  defp deliver_event_group(:notification, [%InteractionEvent{type: type} | _] = events)
       when type in [:upvote, :collect] do
    InboxAccess.deliver(events)
  end

  defp deliver_event_group(:notification, _events), do: {:ok, :terminated}
  defp deliver_event_group(role, [event | _]), do: deliver(role, event)

  defp deliver_upvote_achievements(events) do
    if Enum.all?(events, &(&1.type == :upvote and &1.action == :add)) do
      recipients =
        events
        |> Enum.reject(&is_nil(&1.author_user_ref))
        |> Enum.frequencies_by(& &1.author_user_ref)

      Enum.reduce_while(
        recipients,
        {:ok, if(map_size(recipients) == 0, do: :terminated, else: :pass)},
        fn {recipient, count}, _ ->
          case Repo.get(User, recipient) do
            nil ->
              {:cont, {:ok, :pass}}

            author ->
              case Accounts.achievements_credit_upvotes_in_transaction(author, count) do
                {:ok, _} = result -> {:cont, result}
                {:error, _} = error -> {:halt, error}
              end
          end
        end
      )
    else
      {:error, :interaction_achievement_group_mismatch}
    end
  end

  defp source(claim) do
    case Repo.one(from(e in InteractionEvent, where: e.id == ^claim.event_id, lock: "FOR SHARE")) do
      nil -> {:error, :interaction_effect_source_missing}
      event -> {:ok, event}
    end
  end

  defp deliver(:achievement, %InteractionEvent{type: :collect} = event), do: collect_credit(event)

  defp deliver(:achievement, %InteractionEvent{
         type: :upvote,
         action: :add,
         author_user_ref: recipient
       })
       when is_integer(recipient) do
    case Repo.get(User, recipient) do
      nil -> {:ok, :terminated}
      author -> Accounts.achievements_achieve(author, :inc, :upvote)
    end
  end

  defp deliver(:achievement, _event), do: {:ok, :terminated}

  @doc """
  身份维护删除收藏事实时撤销净奖励，并阻止迟到新增奖励复活。

  ## Examples

      Effects.retire_collect_credits([fact.id])
  """
  def retire_collect_credits(fact_ids) when is_list(fact_ids) do
    refs = Enum.map(fact_ids, &"article_collect/#{&1}")

    recipients =
      Repo.all(
        from(c in CollectCredit,
          where: c.fact_ref in ^refs and c.credited and not c.removed,
          where: not is_nil(c.beneficiary_user_ref),
          select: c.beneficiary_user_ref,
          distinct: true,
          order_by: c.beneficiary_user_ref
        )
      )

    locked =
      Repo.all(
        from(u in User,
          where: u.id in ^recipients,
          order_by: u.id,
          select: u.id,
          lock: "FOR NO KEY UPDATE SKIP LOCKED"
        )
      )

    if locked == recipients do
      now = DateTime.utc_now(:second)

      Repo.insert_all(
        CollectCredit,
        Enum.map(refs, &%{fact_ref: &1, removed: true, inserted_at: now, updated_at: now}),
        on_conflict: :nothing
      )

      credits =
        Repo.all(
          from(c in CollectCredit,
            where: c.fact_ref in ^refs,
            order_by: c.fact_ref,
            lock: "FOR UPDATE"
          )
        )

      Enum.reduce_while(credits, {:ok, :retired}, fn credit, _ ->
        case apply_collect_credit(credit, :remove) do
          {:ok, _} -> {:cont, {:ok, :retired}}
          {:error, _} = error -> {:halt, error}
        end
      end)
    else
      {:error, :interaction_identity_cleanup_busy}
    end
  end

  defp collect_credit(event) do
    recipient =
      Repo.one(
        from(e in InteractionEvent,
          where: e.fact_ref == ^event.fact_ref and e.type == :collect and e.action == :add,
          select: e.author_user_ref
        )
      )

    now = DateTime.utc_now(:second)

    Repo.insert_all(
      CollectCredit,
      [
        %{
          fact_ref: event.fact_ref,
          beneficiary_user_ref: recipient,
          inserted_at: now,
          updated_at: now
        }
      ],
      on_conflict: :nothing
    )

    credit =
      Repo.one!(
        from(c in CollectCredit, where: c.fact_ref == ^event.fact_ref, lock: "FOR UPDATE")
      )

    apply_collect_credit(credit, event.action)
  end

  defp apply_collect_credit(%CollectCredit{removed: true}, _action), do: {:ok, :pass}

  defp apply_collect_credit(
         %CollectCredit{credited: true, beneficiary_user_ref: recipient} = credit,
         :remove
       )
       when is_integer(recipient) do
    with %User{} = author <- Repo.get(User, recipient),
         {:ok, _} <- Accounts.achievements_achieve(author, :dec, :collect) do
      Repo.update(Ecto.Changeset.change(credit, removed: true, credited: false))
    else
      nil -> Repo.update(Ecto.Changeset.change(credit, removed: true, credited: false))
      {:error, _} = error -> error
    end
  end

  defp apply_collect_credit(credit, :remove) do
    Repo.update(Ecto.Changeset.change(credit, removed: true, credited: false))
  end

  defp apply_collect_credit(%CollectCredit{credited: true}, :add), do: {:ok, :pass}

  defp apply_collect_credit(%CollectCredit{beneficiary_user_ref: recipient} = credit, :add)
       when is_integer(recipient) do
    with %User{} = author <- Repo.get(User, recipient),
         {:ok, _} <- Accounts.achievements_achieve(author, :inc, :collect) do
      Repo.update(Ecto.Changeset.change(credit, credited: true))
    else
      nil -> {:ok, :terminated}
      {:error, _} = error -> error
    end
  end

  defp apply_collect_credit(_credit, :add), do: {:ok, :terminated}
end
