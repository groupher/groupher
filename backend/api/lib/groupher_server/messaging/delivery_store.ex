defmodule GroupherServer.Messaging.DeliveryStore do
  @moduledoc """
  MSG5.a 隔离写入。原 Notice 分配投递身份，排期及冻结服从同一行锁。
  仅允许同步内存替身。调用前重新读取夹具证据，禁止在事务中执行网络请求。

      Notice -> Delivery -> frozen Attempt -> isolated provider -> reconciliation
  """

  alias GroupherServer.Repo
  alias GroupherServer.Messaging.{DeliveryAttempt, DeliverySchedule, DeliveryWindow}

  @doc "以原 Notice 和范围分配或重排。重复修订拒绝，不能覆盖冻结归属。"
  def plan(notice_id, scope, revision, route, due) do
    transaction(fn ->
      case query(
             """
             INSERT INTO messaging.notice_deliveries
               (notice_id,channel,delivery_scope,state,inserted_at,updated_at)
             VALUES ($1,'email',$2,'pending',now(),now())
             ON CONFLICT (notice_id,channel,delivery_scope) DO NOTHING RETURNING id
             """,
             [notice_id, scope]
           ).rows do
        [[id]] ->
          [[recipient]] =
            query(
              "SELECT recipient_id FROM messaging.notice_facts WHERE id=$1",
              [notice_id]
            ).rows

          schedule = %DeliverySchedule{}
          save_plan(schedule, id, recipient, revision, route, due)

        [] ->
          [[id]] =
            query(
              """
              SELECT id FROM messaging.notice_deliveries
              WHERE notice_id=$1 AND channel='email' AND delivery_scope=$2
              """,
              [notice_id, scope]
            ).rows

          schedule = lock_items([id])
          item = Map.get(schedule.items, id) || Repo.rollback(:missing_schedule)

          schedule =
            if item.attempt && released?(id),
              do: put_in(schedule.items[id].attempt, nil),
              else: schedule

          save_plan(schedule, id, elem(item.route, 0), revision, route, due)
      end
    end)
  end

  defp released?(id) do
    query("SELECT state FROM messaging.notice_deliveries WHERE id=$1", [id]).rows == [
      ["cancelled"]
    ]
  end

  defp save_plan(schedule, id, recipient, revision, {recipient, address, disclosure} = route, due) do
    planned = result(DeliverySchedule.plan(schedule, id, revision, route, due))
    slot = planned.items[id].slot
    {encoded, due_at} = encode_slot(slot)

    query(
      """
      INSERT INTO messaging.email_deliveries
        (delivery_id,address_revision,disclosure,slot,due_at,eligibility,inserted_at,updated_at)
      VALUES ($1,$2,$3,$4,$5,'planned',now(),now())
      ON CONFLICT (delivery_id) DO UPDATE SET address_revision=EXCLUDED.address_revision,
        disclosure=EXCLUDED.disclosure,slot=EXCLUDED.slot,due_at=EXCLUDED.due_at,
        eligibility='planned',owner=NULL,attempt_id=NULL,updated_at=now()
      """,
      [id, address, to_string(disclosure), encoded, due_at]
    )

    state = if slot, do: "pending", else: "cancelled"

    query(
      """
      UPDATE messaging.notice_deliveries SET generation=$2,state=$3,updated_at=now()
      WHERE id=$1
      """,
      [id, revision, state]
    )

    id
  end

  defp save_plan(_, _, _, _, _, _), do: Repo.rollback(:invalid_route)

  @doc "同一批按投递 ID 顺序加锁，重排使旧领取失效。"
  def claim(ids, owner, now, enabled) when length(ids) in 1..100 and is_binary(owner) do
    if Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_-]{0,127}\z/, owner) do
      claim_due(ids, owner, now, enabled)
    else
      {:error, :not_claimable}
    end
  end

  def claim(_, _, _, _), do: {:error, :not_claimable}

  defp claim_due(ids, owner, now, enabled) do
    transaction(fn ->
      schedule = lock_items(ids)
      {_, claim} = result(DeliverySchedule.claim(schedule, ids, owner, now, enabled))

      query(
        "UPDATE messaging.email_deliveries SET owner=$2,updated_at=now() WHERE delivery_id=ANY($1)",
        [ids, owner]
      )

      claim
    end)
  end

  @doc "从锁内读取当前证据，原子提交逐项分流、请求及归属。"
  def freeze(claim, identity, request_ref, current) do
    transaction(fn ->
      if map_size(claim.revisions) not in 1..100, do: Repo.rollback(:stale_claim)
      schedule = lock_items(Map.keys(claim.revisions))

      {_, frozen} =
        result(
          DeliverySchedule.freeze_checked(schedule, claim, identity, request_ref, current.())
        )

      for status <- [:invalid, :deferred] do
        ids = for {id, {:error, ^status}} <- frozen.outcomes, do: id

        if ids != [] do
          query(
            """
            UPDATE messaging.email_deliveries SET owner=NULL,slot=NULL,due_at=NULL,
              eligibility=$2,updated_at=now() WHERE delivery_id=ANY($1)
            """,
            [ids, to_string(status)]
          )

          update_state(ids, "cancelled")
        end
      end

      if frozen.attempt, do: persist_attempt(frozen, claim.revisions)
      frozen
    end)
  end

  defp persist_attempt(%{attempt: attempt, outcomes: outcomes}, revisions) do
    {:email, account, key, generation} = attempt.identity

    [[id]] =
      case query(
             """
             INSERT INTO messaging.email_attempts
               (account,request_key,generation,owner,request_ref,message,item_count,inserted_at,updated_at)
             VALUES ($1,$2,$3,$4,$5,$6,$7,now(),now())
             ON CONFLICT (account,request_key) DO NOTHING RETURNING id
             """,
             [
               account,
               key,
               generation,
               attempt.owner,
               attempt.request_ref,
               attempt.message,
               length(attempt.items)
             ]
           ).rows do
        [] -> Repo.rollback(:stale_claim)
        rows -> rows
      end

    rows =
      for delivery <- attempt.items do
        {:ok, reason} = outcomes[delivery]

        %{
          attempt_id: id,
          delivery_id: delivery,
          revision: revisions[delivery],
          continuity: attempt.continuity[delivery],
          reason: to_string(reason)
        }
      end

    Repo.insert_all("email_attempt_items", rows, prefix: "messaging")

    query(
      "UPDATE messaging.email_deliveries SET attempt_id=$2,updated_at=now() WHERE delivery_id=ANY($1)",
      [attempt.items, id]
    )

    update_state(attempt.items, "unknown")
  end

  defp update_state(ids, state) do
    query(
      """
      UPDATE messaging.notice_deliveries SET state=$2,updated_at=now(),
        accepted_at=CASE WHEN $2::varchar='accepted' THEN now() ELSE NULL END
      WHERE id=ANY($1)
      """,
      [ids, state]
    )
  end

  @doc "首次领取独立提交。第二次复核后只调用同步内存替身，失联只允许原键对账。"
  def invoke(identity, current, provider) do
    with {:ok, :claimed} <-
           transaction(fn ->
             {id, schedule, attempt} = lock_attempt(identity)
             verify_request(schedule, attempt, current.())

             query(
               "UPDATE messaging.email_attempts SET started=true,updated_at=now() WHERE id=$1",
               [id]
             )

             :claimed
           end) do
      transaction(fn ->
        {_, schedule, attempt} = lock_attempt(identity)
        if not attempt.started, do: Repo.rollback(:reconcile_only)
        # 仅复核刚提交的领取，不持久化第二次许可。
        {_, account, key, _} = identity
        checking = put_in(schedule.attempts[{account, key}], %{attempt | started: false})
        verify_request(checking, attempt, current.())
        provider.(attempt.message)
      end)
    end
  end

  defp verify_request(schedule, attempt, evidence) do
    if evidence[:message] != attempt.message, do: Repo.rollback(:reconcile_only)
    result(DeliverySchedule.start(schedule, attempt.identity, evidence))
  end

  @doc "原身份对账。终局重放不写；封键后仍需更高修订才能重新排期。"
  def observe({identity, _} = event) do
    transaction(fn ->
      {id, _, attempt} = lock_attempt(identity)
      updated = result(DeliveryAttempt.observe(attempt, event))

      if updated != attempt do
        {outcome, delay} =
          case updated.outcome do
            {:rate_limited, seconds} -> {"rate_limited", seconds}
            other -> {to_string(other), nil}
          end

        query(
          """
          UPDATE messaging.email_attempts SET state=$2,outcome=$3,retry_after_seconds=$4,
            updated_at=now() WHERE id=$1
          """,
          [id, to_string(updated.state), outcome, delay]
        )

        case updated.state do
          :confirmed -> update_state(updated.items, "accepted")
          :released -> update_state(updated.items, "cancelled")
          :unknown -> {:ok, :unchanged}
        end
      end

      updated
    end)
  end

  defp lock_attempt({:email, account, key, generation} = identity) do
    case query(
           """
           SELECT id,owner,request_ref,message,item_count,state,started,outcome,retry_after_seconds
           FROM messaging.email_attempts WHERE account=$1 AND request_key=$2 AND generation=$3 FOR UPDATE
           """,
           [account, key, generation]
         ).rows do
      [] ->
        Repo.rollback(:attempt_mismatch)

      [[id, owner, ref, message, count, state, started, outcome, delay]] ->
        rows =
          query(
            """
            SELECT delivery_id,revision,continuity FROM messaging.email_attempt_items
            WHERE attempt_id=$1 ORDER BY delivery_id
            """,
            [id]
          ).rows

        ids = Enum.map(rows, &hd/1)
        schedule = lock_items(ids)

        if length(rows) != count or
             (state != "released" and not owned?(schedule, rows, identity, owner)) do
          Repo.rollback(:ownership_lost)
        end

        continuity = Map.new(rows, fn [delivery, _, epoch] -> {delivery, epoch} end)

        attempt = %DeliveryAttempt{
          identity: identity,
          items: ids,
          owner: owner,
          request_ref: ref,
          message: Map.new(message, fn {k, v} -> {atom(k), v} end),
          continuity: continuity,
          state: atom(state),
          started: started,
          outcome: if(delay, do: {:rate_limited, delay}, else: atom(outcome))
        }

        {id, %{schedule | attempts: %{{account, key} => attempt}}, attempt}
    end
  end

  defp lock_attempt(_identity), do: Repo.rollback(:attempt_mismatch)

  defp owned?(schedule, rows, identity, owner) do
    Enum.all?(rows, fn [delivery, revision, _] ->
      match?(%{attempt: ^identity, revision: ^revision, owner: ^owner}, schedule.items[delivery])
    end)
  end

  defp lock_items(ids) do
    rows =
      query(
        """
        SELECT d.id,d.generation,n.recipient_id,e.address_revision,e.disclosure,e.slot,
          e.owner,e.eligibility,a.account,a.request_key,a.generation,d.state
        FROM messaging.notice_deliveries d
        JOIN messaging.notice_facts n ON n.id=d.notice_id
        JOIN messaging.email_deliveries e ON e.delivery_id=d.id
        LEFT JOIN messaging.email_attempts a ON a.id=e.attempt_id
        WHERE d.id=ANY($1) ORDER BY d.id FOR UPDATE OF d,e
        """,
        [ids]
      ).rows

    items =
      Map.new(rows, fn [
                         id,
                         revision,
                         recipient,
                         address,
                         disclosure,
                         slot,
                         owner,
                         status,
                         account,
                         key,
                         generation,
                         state
                       ] ->
        identity =
          if state in ["unknown", "accepted"] or (state == "cancelled" and not is_nil(key)),
            do: {:email, account, key, generation}

        {id,
         %{
           revision: revision,
           route: {recipient, address, atom(disclosure)},
           slot: decode_slot(slot),
           owner: owner,
           eligibility: atom(status),
           attempt: identity
         }}
      end)

    %DeliverySchedule{items: items}
  end

  defp encode_slot(nil), do: {nil, nil}

  defp encode_slot({frequency, %DeliveryWindow{} = window}) do
    {Map.put(Map.from_struct(window), :frequency, frequency), DateTime.from_unix!(window.due_at)}
  end

  defp encode_slot({frequency, second}) do
    {%{frequency: frequency, due_at: second}, DateTime.from_unix!(second)}
  end

  defp decode_slot(nil), do: nil

  defp decode_slot(%{
         "frequency" => frequency,
         "opens_at" => first,
         "closes_at" => last,
         "due_at" => due
       }) do
    {atom(frequency), %DeliveryWindow{opens_at: first, closes_at: last, due_at: due}}
  end

  defp decode_slot(%{"frequency" => frequency, "due_at" => due}), do: {atom(frequency), due}

  defp atom(nil), do: nil
  defp atom(value), do: String.to_existing_atom(value)

  defp transaction(fun) do
    if Repo.in_transaction?(), do: {:error, :nested_transaction}, else: Repo.transaction(fun)
  end

  defp result({:ok, value}), do: value
  defp result({:error, reason}), do: Repo.rollback(reason)
  defp query(sql, binds), do: Ecto.Adapters.SQL.query!(Repo, sql, binds)
end
