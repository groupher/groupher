defmodule GroupherServer.Test.CMS.Tickets.NoticeDeliveryTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  import GroupherServer.Support.Factory

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{Activity, CMS, EventHub, Messaging, Performance, Repo}
  alias Activity.Model.TicketLog
  alias CMS.Model.{BindingInstance, CommandReceipt, CommunityAdmin, TicketUpdate}
  alias CMS.Tickets.NoticeFact
  alias EventHub.{Model, Runner, WorkItems}
  alias Messaging.NotificationRead
  alias Performance.SqlCapture

  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"

  setup do
    key = :ticket_notice_joint
    previous = Application.fetch_env(:groupher_server, key)
    Application.put_env(:groupher_server, key, true)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:groupher_server, key, value)
        :error -> Application.delete_env(:groupher_server, key)
      end
    end)

    :ok = Sandbox.checkout(Repo)
    suffix = String.slice(Ecto.UUID.generate(), 0, 12)
    {:ok, actor} = db_insert(:user, login: "admin_" <> suffix)
    {:ok, owner} = db_insert(:user, login: "owner_" <> suffix)
    {:ok, reader} = db_insert(:user, login: "reader_" <> suffix)
    {:ok, late} = db_insert(:user, login: "late_" <> suffix)
    slug = "ticket-" <> suffix
    {:ok, site} = mock_community(owner, %{slug: slug, aka: slug, title: slug})
    {^site, post, _, _} = mock_article(:post, site, owner)

    permissions =
      Map.new(
        ~w(ticket.create ticket.link_source ticket.read_internal ticket.update ticket.transition ticket.manage_visibility),
        &{&1, true}
      )

    %CommunityAdmin{}
    |> CommunityAdmin.changeset(%{
      user_id: actor.id,
      community_id: site.id,
      permissions: permissions
    })
    |> Repo.insert!()

    {:ok, ticket} =
      CMS.Tickets.create_from_post(
        site,
        post.id,
        %{title: "Ticket #{suffix}", digest: "Progress"},
        actor,
        Ecto.UUID.generate()
      )

    ctx = %{
      site: site,
      actor: actor,
      owner: owner,
      reader: reader,
      late: late,
      post: post,
      ticket: ticket
    }

    ctx
  end

  test "发布固定名单与角色，排除操作者和后来参与者", ctx do
    {:ok, _} = comment(ctx, ctx.owner)
    {:ok, _} = comment(ctx, ctx.reader)
    {:ok, _} = comment(ctx, ctx.actor)
    command = Ecto.UUID.generate()
    publish_once = publication(ctx, command)
    {result, sql} = SqlCapture.capture("ticket", "publish", publish_once)
    assert {:ok, ticket} = result

    IO.inspect({SqlCapture.counts(sql.queries)["sql-count"], sql.elapsedUs},
      label: "ticket publish SQL"
    )

    [owner, reader] = events(command)
    assert owner.payload["recipient_id"] == ctx.owner.id
    assert reader.payload["recipient_id"] == ctx.reader.id
    assert owner.payload["action"] == "published"
    assert owner.payload["actor_id"] == ctx.actor.id
    assert owner.payload["scope_ref"] == Repo.get_by!(BindingInstance, article_id: ticket.id).id
    log = Repo.get_by!(TicketLog, event_ref: owner.payload["activity_ref"])
    assert log.event_ref == owner.payload["occurrence_ref"]
    assert log.occurred_at == owner.occurred_at
    assert length(Jason.decode!(owner.payload["basis"])) == 2
    assert {:ok, _} = comment(ctx, ctx.late)
    assert {:ok, _} = publish_once.()
    assert [^owner, ^reader] = events(command)

    for event <- [owner, reader] do
      assert {:ok, [%{status: :completed}]} = consume(event)
    end

    assert {:ok, _} = EventHub.handoff(NoticeFact.registry!(), owner.id, %{})
    assert {:ok, %{notification: 1}} = NotificationRead.summary(ctx.owner.id)
    assert {:ok, %{notification: 1}} = NotificationRead.summary(ctx.reader.id)
    assert {:ok, %{notification: 0}} = NotificationRead.summary(ctx.late.id)
    assert {:ok, %{notification: 0}} = NotificationRead.summary(ctx.actor.id)
  end

  test "原参与者删除评论后撤权，新增评论不能恢复旧通知", ctx do
    {:ok, comment} = comment(ctx, ctx.reader)
    command = Ecto.UUID.generate()
    assert {:ok, _} = publish(ctx, command)
    [_owner, reader] = events(command)
    assert {:ok, [%{status: :completed}]} = consume(reader)
    assert {:ok, %{notification: 1}} = NotificationRead.summary(ctx.reader.id)
    assert {:ok, _} = CMS.Comments.delete_comment(comment, ctx.reader, Ecto.UUID.generate())
    assert {:ok, _} = comment(ctx, ctx.reader)
    check = Repo.get_by!(Model.Event, causation_id: reader.id)
    assert {:ok, [%{status: :completed}]} = consume(check)
    assert {:ok, %{notification: 0}} = NotificationRead.summary(ctx.reader.id)
  end

  test "首次接收前撤权，重查先于原事件也不能补发", ctx do
    {:ok, comment} = comment(ctx, ctx.reader)
    command = Ecto.UUID.generate()
    assert {:ok, _} = publish(ctx, command)
    [_owner, reader] = events(command)
    assert {:ok, _} = CMS.Comments.delete_comment(comment, ctx.reader, Ecto.UUID.generate())
    check = Repo.get_by!(Model.Event, causation_id: reader.id)
    assert {:ok, [%{status: :completed}]} = consume(check)
    assert {:ok, [%{status: :completed}]} = consume(reader)
    assert {:ok, %{notification: 0}} = NotificationRead.summary(ctx.reader.id)
  end

  test "原活动和受信收件人必须与持久事实一致", ctx do
    command = Ecto.UUID.generate()
    assert {:ok, _} = publish(ctx, command)
    [record] = events(command)

    assert {:ok, event} =
             EventHub.source_event(NoticeFact.registry!(), record.id, :ticket_noticed, 1)

    assert {:ok, :confirmed} = CMS.Tickets.NoticeAuthority.current(event.payload, event.meta)

    assert {:ok, :withdrawn} =
             CMS.Tickets.NoticeAuthority.current(
               %{event.payload | recipient_id: ctx.late.id},
               event.meta
             )

    assert {:error, :invalid_ticket_notice} =
             CMS.Tickets.NoticeAuthority.current(
               %{event.payload | actor_id: ctx.reader.id},
               event.meta
             )

    assert {:error, :invalid_ticket_notice} =
             CMS.Tickets.NoticeAuthority.current(
               %{event.payload | sequence: event.payload.sequence + 1},
               event.meta
             )
  end

  test "进展修正终止原更新，迟到投递不复活，内部进展无公开来源", ctx do
    {:ok, _} = publish(ctx, Ecto.UUID.generate())
    command = Ecto.UUID.generate()
    assert {:ok, _} = update(ctx, :public, nil, command)
    [original] = events(command)
    update = Repo.get!(TicketUpdate, original.payload["occurrence_ref"])
    assert update.published_at == original.occurred_at
    assert original.payload["action"] == "ticket_update"

    private = Ecto.UUID.generate()
    assert {:ok, _} = update(ctx, :internal, nil, private)
    assert events(private) == []

    correction = Ecto.UUID.generate()
    assert {:ok, _} = update(ctx, :public, update.id, correction)
    [replacement] = events(correction)
    assert replacement.payload["occurrence_ref"] != update.id
    assert {:ok, [%{status: :completed}]} = consume(original)
    assert {:ok, %{notification: 0}} = NotificationRead.summary(ctx.owner.id)
    assert {:ok, [%{status: :completed}]} = consume(replacement)
    assert {:ok, %{notification: 1}} = NotificationRead.summary(ctx.owner.id)
  end

  test "撤销与重发按原活动终局，保留新的来源身份", ctx do
    command = Ecto.UUID.generate()
    {:ok, ticket} = publish(ctx, command)
    [original] = events(command)
    assert {:ok, [%{status: :completed}]} = consume(original)
    assert {:ok, %{notification: 1}} = NotificationRead.summary(ctx.owner.id)
    draft = Ecto.UUID.generate()

    assert {:ok, _} =
             CMS.Tickets.move_to_draft(
               ctx.site,
               ticket.id,
               "review",
               ticket.lifecycle_version,
               ctx.actor,
               draft
             )

    check = Repo.get_by!(Model.Event, causation_id: original.id)
    assert {:ok, [%{status: :completed}]} = consume(check)
    assert {:ok, %{notification: 0}} = NotificationRead.summary(ctx.owner.id)
    next = Ecto.UUID.generate()
    assert {:ok, _} = publish(ctx, next)
    [new] = events(next)
    refute original.payload["occurrence_ref"] == new.payload["occurrence_ref"]
    assert {:ok, [%{status: :completed}]} = consume(new)
    assert {:ok, %{notification: 1}} = NotificationRead.summary(ctx.owner.id)
  end

  test "真实工作状态与事务回滚", ctx do
    {:ok, ticket} = publish(ctx, Ecto.UUID.generate())

    assert {:ok, _} =
             CMS.Tickets.create_worker(
               ctx.site,
               ticket.id,
               %{title: "Review"},
               ticket.workflow_version,
               ctx.actor,
               Ecto.UUID.generate()
             )

    {:ok, ticket} = CMS.Tickets.internal_ticket(ctx.site, ticket.id, ctx.actor)
    command = Ecto.UUID.generate()

    run = fn ->
      CMS.Tickets.transition(
        ctx.site,
        ticket.id,
        :wip,
        ticket.workflow_version,
        ctx.actor,
        command
      )
    end

    assert {:error, {:abort, id}} =
             Repo.transact_result(fn ->
               assert {:ok, _} = run.()
               [event] = events(command)
               {:error, {:abort, event.id}}
             end)

    refute Repo.get(Model.Event, id)
    assert {:ok, _} = run.()
    [event] = events(command)
    assert event.payload["action"] == "work_status_changed"
    assert {:ok, [%{status: :completed}]} = consume(event)
    assert {:ok, %{notification: 1}} = NotificationRead.summary(ctx.owner.id)
  end

  defp comment(ctx, actor) do
    CMS.Comments.create_comment(
      ctx.site,
      :post,
      ctx.post.inner_id,
      mock_comment("Ticket progress"),
      actor,
      Ecto.UUID.generate()
    )
  end

  defp publish(ctx, command) do
    run = publication(ctx, command)
    run.()
  end

  defp publication(ctx, command) do
    {:ok, current} = CMS.Tickets.internal_ticket(ctx.site, ctx.ticket.id, ctx.actor)
    preview = CMS.Tickets.Publication.preview_anchor(ctx.site, current.id)

    fn ->
      CMS.Tickets.publish(
        ctx.site,
        current.id,
        "Reviewed",
        current.working_copy_revision,
        current.lifecycle_version,
        current.workflow_version,
        ctx.actor,
        command,
        preview
      )
    end
  end

  defp update(ctx, visibility, prior, command) do
    {:ok, current} = CMS.Tickets.internal_ticket(ctx.site, ctx.ticket.id, ctx.actor)

    CMS.Tickets.add_update(
      ctx.site,
      current.id,
      "Updated #{command}",
      visibility,
      prior,
      current.lifecycle_version,
      current.workflow_version,
      ctx.actor,
      command
    )
  end

  defp events(command) do
    operation = Repo.get_by!(CommandReceipt, command_id: command).operation_ref

    Repo.all(
      from(e in Model.Event, where: e.type == "ticket_noticed" and e.operation_ref == ^operation)
    )
    |> Enum.sort_by(& &1.payload["recipient_id"])
  end

  defp consume(event) do
    registry = NoticeFact.registry!()
    assert {:ok, _} = EventHub.handoff(registry, event.id, %{})
    work = Repo.get_by!(Model.WorkItem, event_id: event.id, listener_key: "ticket_notice")
    {:ok, claim} = WorkItems.claim(work.id)
    Runner.run(registry, :ticket_notice, [claim])
  end
end
