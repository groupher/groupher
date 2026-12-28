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

  defp admit(run, commands) do
    unless System.get_env("RUNNER_ENVIRONMENT") == "github-hosted" and
             System.get_env("GITHUB_JOB") == "scenarios" and
             System.get_env("SCENARIO_INBOX") == "1" and
             System.get_env("CI") == "true" and
             Regex.match?(~r/\Ae2e-[0-9a-f]{8}-[0-9a-f]{3}\z/, run) and
             Enum.all?(commands, &(Ecto.UUID.cast(&1) == {:ok, &1})),
           do: raise("Unexpected inbox evidence target")

    {:ok, _} = Application.ensure_all_started(:ecto_sql)
    {:ok, _} = Application.ensure_all_started(:postgrex)
    {:ok, _} = Repo.start_link(pool_size: 1)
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
