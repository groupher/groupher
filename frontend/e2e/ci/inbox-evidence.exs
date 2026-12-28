# Only the hosted scenario job can inspect the two commands belonging to its Seed run.
defmodule InboxEvidence do
  import Ecto.Query

  alias GroupherServer.{Repo, Seed}
  alias GroupherServer.CMS.Model.{CommandReceipt, Community}
  alias GroupherServer.EventHub.Model.{Event, WorkItem}

  def run([run, mention, reply]) do
    unless System.get_env("RUNNER_ENVIRONMENT") == "github-hosted" and
             System.get_env("GITHUB_JOB") == "scenarios" and
             System.get_env("SCENARIO_INBOX") == "1" and
             System.get_env("CI") == "true" and
             Regex.match?(~r/\Ae2e-[0-9a-f]{8}-[0-9a-f]{3}\z/, run) and
             Enum.all?([mention, reply], &(Ecto.UUID.cast(&1) == {:ok, &1})),
           do: raise("Unexpected inbox evidence target")

    {:ok, _} = Application.ensure_all_started(:ecto_sql)
    {:ok, _} = Application.ensure_all_started(:postgrex)
    {:ok, _} = Repo.start_link(pool_size: 1)
    {:ok, :pass} = Seed.Target.admit()
    {:ok, owner, binding} = Seed.Run.user(run, "owner")
    {:ok, member, _} = Seed.Run.user(run, "member")
    site = Repo.get_by!(Community, slug: run, user_id: owner.id)
    true = site.id in binding.raw["communities"]

    report = %{
      mention: inspect_command(mention, owner.id, member.id, site.ref),
      reply: inspect_command(reply, owner.id, member.id, site.ref)
    }

    IO.puts("INBOX_EVIDENCE:" <> Jason.encode!(report))
  end

  defp inspect_command(command, actor, recipient, community) do
    receipt =
      Repo.get_by!(CommandReceipt,
        initiator_type: "user",
        initiator_key: to_string(actor),
        command_id: command
      )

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
