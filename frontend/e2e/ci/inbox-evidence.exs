# Only the hosted scenario job can inspect the two commands belonging to its Seed run.
defmodule InboxEvidence do
  import Ecto.Query

  alias GroupherServer.{Repo, Seed}
  alias GroupherServer.CMS.Model.{CommandReceipt, Community}
  alias GroupherServer.EventHub.Model.{Event, WorkItem}
  alias GroupherServer.Subs.Model.Match

  def run([run, mention, reply]) do
    {owner, member, site} = admit(run, [mention, reply])

    report = %{
      mention: inspect_command(mention, owner.id, member.id, site.ref),
      reply: inspect_command(reply, owner.id, member.id, site.ref)
    }

    output(report)
  end

  def run([run, "private-edit", command, original_member, condition, message, timeout]) do
    {owner, member, site} = admit(run, [command])

    [original_member, condition, message, timeout] =
      Enum.map([original_member, condition, message, timeout], &String.to_integer/1)

    true = timeout in 1..135_000
    true = Enum.all?([original_member, condition, message], &(&1 > 0))
    receipt = receipt!(command, owner.id)
    deadline = System.monotonic_time(:millisecond) + timeout

    evidence = fn ->
      merged?(receipt.operation_ref, site.ref, member.id, original_member, condition, message)
    end

    output(%{merged: await_merge(evidence, deadline)})
  end

  # 仅在用例结束后读取本命令的持久状态，不触发派发或补扫。
  def run([run, "timeline", command, message]) do
    {owner, member, _site} = admit(run, [command])
    receipt = receipt!(command, owner.id)
    message = String.to_integer(message)
    true = message >= 0
    output(timeline(receipt, member.id, message))
  end

  defp admit(run, commands) do
    ci? = System.get_env("CI") == "true"

    if ci? do
      unless System.get_env("RUNNER_ENVIRONMENT") == "github-hosted" and
               System.get_env("GITHUB_JOB") == "scenarios" and
               System.get_env("SCENARIO_INBOX") == "1" do
        raise("Unexpected inbox evidence target")
      end
    else
      local = System.fetch_env!("INBOX_LOCAL_OBSERVATION") |> Jason.decode!()
      {root, 0} = System.cmd("git", ["rev-parse", "--show-toplevel"])
      {head, 0} = System.cmd("git", ["rev-parse", "HEAD"])
      true = System.get_env("DEV_HUB_MANAGED_ENVIRONMENT") == "true"
      true = System.get_env("GITHUB_ACTIONS") != "true"
      true = Path.expand("../..") == local["root"] and String.trim(root) == local["root"]
      true = String.trim(head) == local["head"]
      true = Regex.match?(~r/\A[0-9a-f]{16}\z/, local["worktreeId"])
      true = String.ends_with?(local["database"], "_" <> local["worktreeId"] <> "_dev")
      true = Repo.config()[:database] == local["database"]

      true =
        Application.fetch_env!(:groupher_server, :managed_database_target)[:database] ==
          local["database"]
    end

    unless Regex.match?(~r/\Ae2e-[0-9a-f]{8}-[0-9a-f]{3}\z/, run) and
             Enum.all?(commands, &(Ecto.UUID.cast(&1) == {:ok, &1})) do
      raise("Unexpected inbox evidence ownership")
    end

    {:ok, _} = Application.ensure_all_started(:ecto_sql)
    {:ok, _} = Application.ensure_all_started(:postgrex)

    {:ok, _} =
      Repo.start_link(
        pool_size: 1,
        parameters:
          Keyword.put(Repo.config()[:parameters] || [], :default_transaction_read_only, "on")
      )

    {:ok, :pass} = Seed.Target.admit()
    {:ok, owner, binding} = Seed.Run.user(run, "owner")
    {:ok, member, _} = Seed.Run.user(run, "member")
    site = Repo.get_by!(Community, slug: run, user_id: owner.id)
    true = site.id in binding.raw["communities"]

    {owner, member, site}
  end

  defp output(report), do: IO.puts("INBOX_EVIDENCE:" <> Jason.encode!(report))

  defp receipt!(command, actor) do
    Repo.get_by!(CommandReceipt,
      initiator_type: "user",
      initiator_key: to_string(actor),
      command_id: command
    )
  end

  defp await_merge(evidence, deadline) do
    remaining = deadline - System.monotonic_time(:millisecond)

    cond do
      remaining <= 0 ->
        false

      evidence.() ->
        true

      true ->
        Process.sleep(min(1_000, remaining))
        await_merge(evidence, deadline)
    end
  end

  defp merged?(operation, community, recipient, member, condition, message) do
    # A single query binds the original mention, topic Match and both confirmed reasons
    # to the same visible message observed by this recipient.
    query =
      from(m in Match,
        join: e in Event,
        on: e.operation_ref == m.operation_ref and e.type == "article_edit_mention_recorded",
        join: n in "notice_facts",
        prefix: "messaging",
        on:
          n.recipient_id == m.recipient_id and n.occurrence_type == "edit" and
            n.scope_type == "binding" and n.scope_ref == m.scope_ref and
            n.occurrence_ref == ^operation and is_nil(n.withdrawn_at),
        join: msg in "messages",
        prefix: "messaging",
        on:
          msg.single_notice_id == n.id and msg.recipient_id == m.recipient_id and
            msg.id == ^message and msg.visible and msg.stream == "mention",
        join: link in "message_members",
        prefix: "messaging",
        on:
          link.message_id == msg.id and link.notice_id == n.id and
            link.recipient_id == m.recipient_id and
            link.visible and link.active,
        join: direct in "notice_reasons",
        prefix: "messaging",
        on:
          direct.notice_id == n.id and direct.type == "mention" and
            direct.instance_ref == e.suboperation_ref,
        join: topic in "notice_reasons",
        prefix: "messaging",
        on:
          topic.notice_id == n.id and topic.type == "subscription" and
            topic.instance_ref == fragment("CAST(? AS text)", m.match_ref),
        where: m.operation_ref == ^operation and m.community_ref == ^community,
        where:
          m.recipient_id == ^recipient and m.member_id == ^member and m.condition_id == ^condition,
        where: m.authorization_type == :public_post_topic and m.topic_revision > 1,
        where:
          m.private_boundary > 0 and
            fragment("?->>'private_member_id' = ?", e.payload, ^to_string(member)),
        where:
          fragment("?->>'private_boundary' = CAST(? AS text)", e.payload, m.private_boundary),
        where: fragment("?->>'recipient_id' = ?", e.payload, ^to_string(recipient)),
        where: fragment("?->>'scope_ref' = CAST(? AS text)", e.payload, m.scope_ref),
        where: fragment("?->>'article_ref' = CAST(? AS text)", e.payload, m.target_ref),
        where: fragment("?->>'selection_ref' = CAST(? AS text)", e.payload, m.selection_ref),
        where: direct.authorization_state == "allowed" and topic.authorization_state == "allowed",
        where: is_nil(direct.revoked_at) and is_nil(topic.revoked_at),
        where: not is_nil(direct.confirmed_at) and not is_nil(topic.confirmed_at),
        where: direct.inbox_generation > 0 and topic.inbox_generation > 0,
        select: 1
      )

    Repo.exists?(query)
  end

  defp timeline(receipt, recipient, message) do
    origin = receipt.inserted_at
    captured = DateTime.utc_now()
    true = DateTime.diff(captured, origin) in 0..300

    events =
      Repo.all(
        from(e in Event,
          where: e.operation_ref == ^receipt.operation_ref,
          order_by: [e.inserted_at, e.id],
          limit: 101,
          select: %{
            id: e.id,
            type: e.type,
            causation_id: e.causation_id,
            occurred_at: e.occurred_at,
            inserted_at: e.inserted_at,
            available_at: e.available_at,
            dispatched_at: e.dispatched_at,
            dispatch_status: e.dispatch_status,
            attempts: e.attempts
          }
        )
      )

    ids = Enum.map(events, & &1.id)

    work =
      Repo.all(
        from(w in WorkItem,
          where: w.event_id in ^ids,
          order_by: [w.inserted_at, w.id],
          limit: 201,
          select: %{
            event_id: w.event_id,
            listener: w.listener_key,
            partition: w.partition,
            inserted_at: w.inserted_at,
            available_at: w.available_at,
            completed_at: w.completed_at,
            updated_at: w.updated_at,
            status: w.status,
            attempts: w.attempts
          }
        )
      )

    lower = DateTime.add(origin, -2, :second)
    workers = ["GroupherServer.Jobs.EventHubWake", "GroupherServer.Jobs.EventHubConsume"]

    jobs =
      Repo.all(
        from(j in Oban.Job,
          prefix: "public",
          where:
            j.worker in ^workers and j.attempted_at >= ^lower and j.attempted_at <= ^captured,
          order_by: [j.attempted_at, j.id],
          limit: 201,
          select: %{
            worker: j.worker,
            args: j.args,
            meta: j.meta,
            state: j.state,
            attempt: j.attempt,
            inserted_at: j.inserted_at,
            scheduled_at: j.scheduled_at,
            attempted_at: j.attempted_at,
            completed_at: j.completed_at
          }
        )
      )

    persisted =
      Repo.one(
        from(m in "messages",
          prefix: "messaging",
          where: m.id == ^message and m.recipient_id == ^recipient,
          select: %{
            inserted_at: type(m.inserted_at, :utc_datetime),
            updated_at: type(m.updated_at, :utc_datetime)
          }
        )
      )

    event_indexes =
      events |> Enum.with_index() |> Map.new(fn {event, index} -> {event.id, index} end)

    %{
      status: "captured",
      captured_at: DateTime.to_iso8601(captured),
      command_kind: receipt.command,
      counts: %{events: length(events), work: length(work), jobs: length(jobs)},
      origin: "command_receipt.inserted_at",
      origin_at: DateTime.to_iso8601(origin),
      truncated: length(events) > 100 or length(work) > 200 or length(jobs) > 200,
      limitations: [
        "Event/WorkItem timestamps have second precision; jobs are temporal candidates, not causal proof.",
        "Jobs from concurrent cases may share this bounded window; current args and latest attempt only.",
        "completed_at is settlement time, not a separately observed claim/start time."
      ],
      events:
        events
        |> Enum.take(100)
        |> Enum.map(fn event ->
          event
          |> Map.drop([:id, :causation_id])
          |> times(origin)
          |> Map.put(:event_index, event_indexes[event.id])
          |> Map.put(:caused_by_index, event_indexes[event.causation_id])
        end),
      work:
        work
        |> Enum.take(200)
        |> Enum.map(fn item ->
          item
          |> Map.delete(:event_id)
          |> times(origin)
          |> Map.put(:event_index, event_indexes[item.event_id])
        end),
      jobs:
        jobs
        |> Enum.take(200)
        |> Enum.map(fn job ->
          job
          |> Map.drop([:args, :meta])
          |> times(origin)
          |> Map.put(:cron, job.meta["cron"] == true)
          |> Map.put(:direct_operation_match, job.args["operation_ref"] == receipt.operation_ref)
          |> Map.put(:listener, job.args["listener"])
          |> Map.put(:partition, job.args["partition"])
        end),
      message: if(persisted, do: times(persisted, origin), else: nil)
    }
  end

  defp times(row, origin) do
    Map.new(row, fn
      {key, %DateTime{} = time} ->
        {key,
         %{utc: DateTime.to_iso8601(time), offset_ms: DateTime.diff(time, origin, :millisecond)}}

      pair ->
        pair
    end)
  end

  defp inspect_command(command, actor, recipient, community) do
    receipt = receipt!(command, actor)

    rows =
      Repo.all(
        from(e in Event,
          left_join: w in WorkItem,
          on: w.event_id == e.id,
          where: e.operation_ref == ^receipt.operation_ref and e.type == "post_comment_noticed",
          where: fragment("?->>'community_ref' = ?", e.payload, ^community),
          where: fragment("?->>'recipient_id' = ?", e.payload, ^to_string(recipient)),
          select:
            {e.dispatch_status, w.status, w.attempts, fragment("?->>'occurrence_ref'", e.payload)}
        )
      )

    Enum.map(rows, fn {dispatch, status, attempts, occurrence} ->
      messages =
        Repo.all(
          from(n in "notice_facts",
            join: link in "message_members",
            on: link.notice_id == n.id,
            join: message in "messages",
            on: message.id == link.message_id,
            where: n.recipient_id == ^recipient and n.occurrence_type == "comment",
            where: n.occurrence_ref == ^occurrence and link.recipient_id == ^recipient,
            select: %{stream: message.stream, active: link.active, visible: message.visible}
          ),
          prefix: "messaging"
        )

      %{dispatch: dispatch, status: status, attempts: attempts, messages: messages}
    end)
  end
end

InboxEvidence.run(System.argv())
