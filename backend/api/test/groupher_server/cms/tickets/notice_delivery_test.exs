defmodule GroupherServer.Test.CMS.Tickets.NoticeDeliveryTest do
  use ExUnit.Case, async: false
  import Ecto.Query

  import GroupherServer.Test.AssertHelper,
    only: [gq_query: 3, gq_mutation: 3, query_error?: 3, mutation_error?: 3, mutation_error?: 4]

  import GroupherServer.Test.ConnSimulator, only: [simu_conn: 1, simu_conn: 2]
  import GroupherServer.Support.Factory

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{Activity, CMS, EventHub, Jobs, Messaging, Performance, Repo, Subs}
  alias Activity.Model.TicketLog
  alias CMS.Model.{BindingInstance, CommandReceipt, CommunityAdmin, TicketUpdate}
  alias CMS.Tickets.NoticeFact
  alias EventHub.{Model, Runner, WorkItems}
  alias Messaging.NotificationRead
  alias Performance.SqlCapture

  if System.get_env("TEST_REF_ISOLATED") != "1" do
    @moduletag :skip
  end

  setup context do
    if context[:subscription_source] do
      for key <- [
            :subs_community_commands,
            :post_publication_joint,
            :post_resource_joint,
            :post_comment_joint
          ] do
        old = Application.fetch_env(:groupher_server, key)
        Application.put_env(:groupher_server, key, true)

        on_exit(fn ->
          case old do
            {:ok, value} -> Application.put_env(:groupher_server, key, value)
            :error -> Application.delete_env(:groupher_server, key)
          end
        end)
      end
    end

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

    {:ok, reader} =
      db_insert(:user, login: "reader_" <> suffix, email: "ticket-#{suffix}@example.invalid")

    {:ok, late} = db_insert(:user, login: "late_" <> suffix)
    slug = "ticket-" <> suffix
    {:ok, site} = mock_community(owner, %{slug: slug, aka: slug, title: slug})

    post =
      if context[:private_ticket] do
        params = %{action: :private, member_id: 0, user_id: 0, boundary: 0}

        assert {:ok, %{boundary: 1}} =
                 CMS.update_private_membership(site, owner, Ecto.UUID.generate(), params)

        grant = %{params | action: :grant, user_id: actor.id, boundary: 1}

        assert {:ok, %{boundary: 2}} =
                 CMS.update_private_membership(site, owner, Ecto.UUID.generate(), grant)

        assert {:ok, %{boundary: 3}} =
                 CMS.update_private_membership(site, owner, Ecto.UUID.generate(), %{
                   grant
                   | user_id: reader.id,
                     boundary: 2
                 })

        attrs = mock_attrs(:post, %{community_id: site.id, author: %{user: owner}})

        attrs =
          attrs
          |> Map.delete(:body)
          |> Map.put(:body_bag, mock_body_bag(mock_rich_text("Ticket source")))

        assert {:ok, %{article: post}} =
                 CMS.Articles.create_and_publish_article(site, :post, attrs, owner,
                   command_id: Ecto.UUID.generate()
                 )

        post
      else
        {^site, post, _, _} = mock_article(:post, site, owner)
        post
      end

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

  @ticket_detail """
  query Ticket($community: String!, $innerId: Int!) {
    ticket(community: $community, innerId: $innerId) {
      id innerId title type status
      feedbackSummary { sourceCount upvotesCount commentsCount views participation { state } }
      sources { type innerId title }
      updates { visibility body }
      activity { entries { id } }
      draftContent { title }
      publishedContent { title }
      publicationPreview lifecycleVersion workflowVersion workingCopyRevision
      workers { id }
    }
  }
  """

  @tag :subscription_source
  @tag :private_ticket
  test "私有 Ticket 编号详情只向当前成员返回已发布内容及可读来源", ctx do
    assert {:ok, _} = publish(ctx, Ecto.UUID.generate())
    assert {:ok, _} = update(ctx, :internal, nil, Ecto.UUID.generate())
    assert {:ok, _} = update(ctx, :public, nil, Ecto.UUID.generate())
    assert {:ok, ticket} = CMS.internal_ticket(ctx.site, ctx.ticket.id, ctx.actor)
    path = %{community: ctx.site.slug, innerId: ticket.inner_id}
    assert query_error?(simu_conn(:guest), @ticket_detail, path)
    assert query_error?(simu_conn(:user, ctx.late), @ticket_detail, path)
    assert {:error, _} = CMS.internal_ticket(ctx.site, ctx.ticket.id, ctx.reader)
    assert {:error, _} = CMS.public_ticket(ctx.site, ticket.inner_id)

    assert %{
             "id" => id,
             "innerId" => number,
             "type" => "USER",
             "title" => title,
             "feedbackSummary" => %{"sourceCount" => 1, "participation" => %{"state" => _}},
             "sources" => [%{"type" => "POST", "title" => post_title}],
             "updates" => [%{"visibility" => "PUBLIC"}],
             "activity" => nil,
             "draftContent" => nil,
             "publicationPreview" => nil,
             "lifecycleVersion" => nil,
             "workflowVersion" => nil,
             "workingCopyRevision" => nil,
             "publishedContent" => %{"title" => title},
             "workers" => []
           } = gq_query(simu_conn(:user, ctx.reader), @ticket_detail, path)

    assert id == to_string(ticket.inner_id)
    assert number == ticket.inner_id
    assert title == ticket.title
    assert post_title == Repo.get!(CMS.Model.ArticlePublic, ctx.post.id).title

    binding =
      Repo.get_by!(CMS.Model.ArticleBinding, article_id: ctx.post.id, community_id: ctx.site.id)

    progress = """
    query PostTicketProgress($community: String!, $postInnerIds: [Int!]!) {
      postTicketProgress(community: $community, postInnerIds: $postInnerIds) {
        postInnerId tickets { innerId title }
      }
    }
    """

    vars = %{community: ctx.site.slug, postInnerIds: [binding.inner_id]}

    assert [%{"tickets" => [%{"innerId" => ^number, "title" => ^title}]}] =
             gq_query(simu_conn(:user, ctx.reader), progress, vars)

    assert {:ok, %{member_id: member}} =
             CMS.private_membership_context_by_ref(ctx.site.ref, ctx.reader.id)

    revoke = %{action: :revoke, user_id: ctx.reader.id, member_id: member, boundary: 3}

    assert {:ok, %{boundary: 4}} =
             CMS.update_private_membership(ctx.site, ctx.owner, Ecto.UUID.generate(), revoke)

    assert query_error?(simu_conn(:user, ctx.reader), @ticket_detail, path)
    assert query_error?(simu_conn(:user, ctx.reader), progress, vars)
  end

  @ticket_choice """
  query TicketSubscriptionChoice($community: String!, $innerId: Int!) {
    ticketSubscriptionChoice(community: $community, innerId: $innerId) {
      scopeRef
      current { subscriptionId revision emailEnabled paused }
    }
  }
  """

  @ticket_update """
  mutation UpdateTicketSubscription(
    $community: String!, $innerId: Int!, $scopeRef: ID!, $commandId: ID!,
    $action: CommunitySubscriptionAction!, $subscriptionId: ID!, $revision: Int!
  ) {
    updateTicketSubscription(
      community: $community, innerId: $innerId, scopeRef: $scopeRef, commandId: $commandId,
      action: $action, subscriptionId: $subscriptionId, revision: $revision
    ) { current { subscriptionId revision emailEnabled paused } }
  }
  """

  @tag :subscription_source
  @tag :private_ticket
  test "私有 Ticket 只投递连续成员的原公开进展，撤权重授不恢复", ctx do
    assert {:ok, _} = publish(ctx, Ecto.UUID.generate())
    article = %CMS.Model.Article{id: ctx.ticket.id, thread: :ticket, community: ctx.site}
    assert {:error, _} = Subs.post_choice(article, ctx.late, :ticket_activity)

    assert {:ok, %{scope_ref: scope, current: nil}} =
             Subs.post_choice(article, ctx.reader, :ticket_activity)

    assert {:ok, ticket} = CMS.internal_ticket(ctx.site, ctx.ticket.id, ctx.actor)
    assert {:error, _} = CMS.public_ticket(ctx.site, ticket.inner_id)
    path = %{community: ctx.site.slug, innerId: ticket.inner_id}

    assert query_error?(simu_conn(:user, ctx.late), @ticket_choice, path)

    assert %{"scopeRef" => ref, "current" => nil} =
             gq_query(simu_conn(:user, ctx.reader), @ticket_choice, path)

    assert ref == to_string(scope)

    input = %{
      action: :select,
      option: :ticket_activity,
      scope_ref: scope,
      subscription_id: 0,
      revision: 0
    }

    assert {:error, _} = Subs.update_post(article, ctx.late, Ecto.UUID.generate(), input)

    vars =
      Map.merge(path, %{
        scopeRef: ref,
        commandId: Ecto.UUID.generate(),
        action: "SELECT",
        subscriptionId: "0",
        revision: 0
      })

    assert mutation_error?(simu_conn(:user, ctx.late), @ticket_update, vars)

    assert mutation_error?(
             simu_conn(:user, ctx.reader),
             @ticket_update,
             %{vars | scopeRef: to_string(scope + 1)},
             6310
           )

    assert %{"current" => %{"revision" => 1, "emailEnabled" => false, "paused" => false} = choice} =
             gq_mutation(simu_conn(:user, ctx.reader), @ticket_update, vars)

    assert %{"scopeRef" => ^ref, "current" => ^choice} =
             gq_query(simu_conn(:user, ctx.reader), @ticket_choice, path)

    assert %{"scopeRef" => ^ref, "current" => nil} =
             gq_query(simu_conn(:user, ctx.owner), @ticket_choice, path)

    internal = Ecto.UUID.generate()
    assert {:ok, _} = update(ctx, :internal, nil, internal)
    internal_operation = Repo.get_by!(CommandReceipt, command_id: internal).operation_ref
    assert events(internal) == []
    refute Repo.get_by(Model.Event, type: "subs_ticket_scan", operation_ref: internal_operation)

    match = private_ticket_match(ctx)

    assert {:error, :email_not_authorized} =
             email_eligibility(match, ctx.reader)

    assert {:ok, nil} =
             Repo.transact_result(fn -> {:ok, Subs.EmailAuthorization.channel(match, true)} end)

    verify_email_preferences(ctx.reader)

    email_vars = %{
      vars
      | commandId: Ecto.UUID.generate(),
        action: "ENABLE_EMAIL",
        subscriptionId: choice["subscriptionId"],
        revision: 1
    }

    assert %{"current" => %{"emailEnabled" => true, "revision" => 2} = enabled} =
             gq_mutation(simu_conn(:user, ctx.reader), @ticket_update, email_vars)

    assert %{"current" => ^enabled} = gq_query(simu_conn(:user, ctx.reader), @ticket_choice, path)

    assert {:error, :email_not_authorized} =
             email_eligibility(match, ctx.reader)

    assert {:ok, _} = Repo.transact_result(fn -> Subs.ResourceEvents.deliver(match) end)

    assert {:ok, %{entries: [%{id: display, read_ref: read_ref}]}} =
             Messaging.inbox_page(ctx.reader.id, :notification, 10, nil)

    assert {:ok, %{url: url, title: title}} =
             Messaging.inbox_detail(ctx.reader.id, to_string(display))

    assert url =~ "/#{ctx.site.slug}/ticket/#{ticket.inner_id}"
    assert title == ticket.title
    assert {:error, _} = Messaging.inbox_detail(ctx.late.id, to_string(display))
    assert {:error, _} = Messaging.confirm_inbox(ctx.late.id, read_ref)

    email_match = private_ticket_match(ctx)

    assert {:ok, _} =
             email_eligibility(email_match, ctx.reader)

    assert {:ok, {generation, generation}} =
             Repo.transact_result(fn ->
               {:ok, Subs.EmailAuthorization.channel(email_match, true)}
             end)

    assert generation > 0

    assert {:error, :email_not_authorized} =
             email_eligibility(email_match, ctx.late)

    assert {:ok, _} = Repo.transact_result(fn -> Subs.ResourceEvents.deliver(email_match) end)

    assert {:ok, [_]} =
             Messaging.DeliveryStore.scan_due(ctx.reader.id, System.system_time(:second), 10)

    refute_received {:email_delivery, _, _}
    revoke = %{action: :revoke, user_id: ctx.reader.id, member_id: match.member_id, boundary: 3}

    assert {:ok, %{boundary: 4}} =
             CMS.update_private_membership(ctx.site, ctx.owner, Ecto.UUID.generate(), revoke)

    assert {:error, _} = Subs.post_choice(article, ctx.reader, :ticket_activity)

    assert {:error, :email_not_authorized} =
             email_eligibility(email_match, ctx.reader)

    assert query_error?(simu_conn(:user, ctx.reader), @ticket_choice, path)
    assert mutation_error?(simu_conn(:user, ctx.reader), @ticket_update, vars)

    assert {:ok, %{boundary: 5}} =
             CMS.update_private_membership(ctx.site, ctx.owner, Ecto.UUID.generate(), %{
               revoke
               | action: :grant,
                 boundary: 4,
                 member_id: 0
             })

    assert {:ok, %{current: nil}} = Subs.post_choice(article, ctx.reader, :ticket_activity)

    assert %{"scopeRef" => ^ref, "current" => nil} =
             gq_query(simu_conn(:user, ctx.reader), @ticket_choice, path)

    assert %{"current" => nil} = gq_mutation(simu_conn(:user, ctx.reader), @ticket_update, vars)

    assert {:error, :email_not_authorized} =
             email_eligibility(email_match, ctx.reader)

    assert {:ok, :terminated} =
             Repo.transact_result(fn -> Subs.ResourceEvents.delivery_eligibility(match) end)

    assert {:ok, _} = Repo.transact_result(fn -> Subs.ResourceEvents.deliver(match) end)
    assert {:ok, _} = Repo.transact_result(fn -> Subs.ResourceEvents.deliver(email_match) end)

    assert {:ok, []} =
             Messaging.DeliveryStore.scan_due(ctx.reader.id, System.system_time(:second), 10)

    assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.reader.id, :notification, 10, nil)
    assert {:error, _} = Messaging.confirm_inbox(ctx.reader.id, read_ref)

    assert %{"current" => %{"subscriptionId" => renewed, "emailEnabled" => false}} =
             gq_mutation(simu_conn(:user, ctx.reader), @ticket_update, %{
               vars
               | commandId: Ecto.UUID.generate()
             })

    refute renewed == choice["subscriptionId"]

    assert {:error, :email_not_authorized} =
             email_eligibility(email_match, ctx.reader)
  end

  defp private_ticket_match(ctx) do
    command = Ecto.UUID.generate()
    assert {:ok, _} = update(ctx, :public, nil, command)
    operation = Repo.get_by!(CommandReceipt, command_id: command).operation_ref
    record = Repo.get_by!(Model.Event, type: "subs_ticket_scan", operation_ref: operation)
    assert record.payload["private_boundary"] == 3
    assert events(command) == []

    assert {:ok, source} =
             EventHub.source_event(
               Subs.ResourceEvents.registry!(),
               record.id,
               :subs_ticket_scan,
               1
             )

    invalid = %{source | payload: Map.delete(source.payload, :private_boundary)}

    assert {:error, :invalid_ticket_notice} =
             Repo.transact_result(fn ->
               CMS.verify_ticket_subscription_in_transaction(invalid)
             end)

    assert {:ok, :completed} =
             Repo.transact_result(fn -> Subs.ResourceEvents.handle(source, nil) end)

    match =
      Repo.get_by!(Subs.Model.Match, recipient_id: ctx.reader.id, source_event_id: record.id)

    assert match.private_boundary == 3 and is_integer(match.member_id)

    match
  end

  defp email_eligibility(match, recipient) do
    Repo.transact_result(fn ->
      Subs.email_delivery_in_transaction(match.match_ref, recipient.id)
    end)
  end

  defp verify_email_preferences(reader) do
    previous = Application.fetch_env(:groupher_server, :email_delivery)

    on_exit(fn ->
      case previous do
        {:ok, config} -> Application.put_env(:groupher_server, :email_delivery, config)
        :error -> Application.delete_env(:groupher_server, :email_delivery)
      end
    end)

    Application.put_env(:groupher_server, :email_delivery, %{
      provider: "isolated",
      enabled: true,
      credential: "local",
      account: Ecto.UUID.generate(),
      sink: self()
    })

    assert {:ok, %{requested: true}} = Messaging.request_email_verification(reader.id)
    assert_receive {:email_verification, _, token}

    assert {:ok, %{verified: true, enabled: false, revision: revision}} =
             Messaging.confirm_email_verification(reader.id, token)

    assert {:ok, %{enabled: true}} = Messaging.update_email_preferences(reader.id, true, revision)
  end

  @tag :subscription_source
  test "真实 Ticket 发布只冻结一个订阅来源，重放沿用原活动及连续绑定", ctx do
    command = Ecto.UUID.generate()
    run = publication(ctx, command)
    assert {:ok, _} = run.()
    assert {:ok, _} = run.()
    operation = Repo.get_by!(CommandReceipt, command_id: command).operation_ref
    record = Repo.get_by!(Model.Event, type: "subs_ticket_scan", operation_ref: operation)
    assert record.payload["action"] == "published"
    assert record.payload["target_ref"] == ctx.ticket.id
    assert record.payload["community_ref"] == ctx.site.ref
    registry = GroupherServer.Subs.ResourceEvents.registry!()
    assert {:ok, source} = EventHub.source_event(registry, record.id, :subs_ticket_scan, 1)

    assert {:ok, {:ok, :current}} =
             Repo.transaction(fn -> CMS.verify_ticket_subscription_in_transaction(source) end)

    altered = %{source | payload: %{source.payload | sequence: source.payload.sequence + 1}}

    assert {:ok, {:error, :invalid_ticket_notice}} =
             Repo.transaction(fn -> CMS.verify_ticket_subscription_in_transaction(altered) end)
  end

  @tag :subscription_source
  test "普通用户选择 Ticket 后只认领新公开进展，取消后原依据失效", ctx do
    assert {:ok, _} = publish(ctx, Ecto.UUID.generate())
    article = %CMS.Model.Article{id: ctx.ticket.id, thread: :ticket, community: ctx.site}

    assert {:ok, %{scope_ref: scope, current: nil}} =
             Subs.post_choice(article, ctx.late, :ticket_activity)

    assert {:ok, ticket} = CMS.internal_ticket(ctx.site, ctx.ticket.id, ctx.actor)
    path = %{community: ctx.site.slug, innerId: ticket.inner_id}

    assert %{"scopeRef" => ref, "current" => nil} =
             gq_query(simu_conn(:user, ctx.late), @ticket_choice, path)

    assert ref == to_string(scope)

    input = %{
      action: :select,
      option: :ticket_activity,
      scope_ref: scope,
      subscription_id: 0,
      revision: 0
    }

    vars =
      Map.merge(path, %{
        scopeRef: ref,
        commandId: Ecto.UUID.generate(),
        action: "SELECT",
        subscriptionId: "0",
        revision: 0
      })

    assert %{"current" => %{"subscriptionId" => id, "revision" => revision}} =
             gq_mutation(simu_conn(:user, ctx.late), @ticket_update, vars)

    assert {:ok, %{current: selected}} = Subs.post_choice(article, ctx.late, :ticket_activity)
    assert to_string(selected.subscription_id) == id
    assert selected.revision == revision

    assert {:ok, %{current: owner_choice}} =
             Subs.update_post(article, ctx.owner, Ecto.UUID.generate(), input)

    assert {:ok, _} = Subs.update_post(article, ctx.reader, Ecto.UUID.generate(), input)
    assert {:ok, comment} = comment(ctx, ctx.reader)
    command = Ecto.UUID.generate()
    assert {:ok, _} = update(ctx, :public, nil, command)
    operation = Repo.get_by!(CommandReceipt, command_id: command).operation_ref
    record = Repo.get_by!(Model.Event, type: "subs_ticket_scan", operation_ref: operation)
    registry = Subs.ResourceEvents.registry!()
    assert {:ok, source} = EventHub.source_event(registry, record.id, :subs_ticket_scan, 1)

    assert {:ok, {:ok, :completed}} =
             Repo.transaction(fn -> Subs.ResourceEvents.handle(source, nil) end)

    match = Repo.get_by!(Subs.Model.Match, recipient_id: ctx.late.id, source_event_id: record.id)
    assert match.condition_option_type == :ticket_activity

    owner_match =
      Repo.get_by!(Subs.Model.Match, recipient_id: ctx.owner.id, source_event_id: record.id)

    assert {:ok, _} = Repo.transact_result(fn -> Subs.ResourceEvents.deliver(owner_match) end)
    assert {:ok, _} = Repo.transact_result(fn -> Subs.ResourceEvents.deliver(match) end)
    [role, reader_role] = events(command)
    assert {:ok, [%{status: :completed}]} = consume(role)
    assert {:ok, [%{status: :completed}]} = consume(reader_role)

    reader_match =
      Repo.get_by!(Subs.Model.Match, recipient_id: ctx.reader.id, source_event_id: record.id)

    assert {:ok, _} = Repo.transact_result(fn -> Subs.ResourceEvents.deliver(reader_match) end)

    assert {:ok, %{entries: [%{id: reader_display}]}} =
             Messaging.inbox_page(ctx.reader.id, :notification, 10, nil)

    assert {:ok, _} = CMS.Comments.delete_comment(comment, ctx.reader, Ecto.UUID.generate())
    check = Repo.get_by!(Model.Event, causation_id: reader_role.id)
    assert {:ok, [%{status: :completed}]} = consume(check)

    assert {:ok, %{entries: [%{id: ^reader_display}]}} =
             Messaging.inbox_page(ctx.reader.id, :notification, 10, nil)

    assert {:ok, %{entries: [%{id: owner_display}]}} =
             Messaging.inbox_page(ctx.owner.id, :notification, 10, nil)

    assert {:ok, %{entries: [%{id: subscriber_display}]}} =
             Messaging.inbox_page(ctx.late.id, :notification, 10, nil)

    assert {:ok, %{url: url}} = Messaging.inbox_detail(ctx.late.id, to_string(subscriber_display))
    assert is_binary(url)
    assert {:error, _} = Messaging.inbox_detail(ctx.owner.id, to_string(subscriber_display))

    anchor = %{
      match_ref: match.match_ref,
      scope_ref: scope,
      actor_id: ctx.actor.id,
      occurrence_ref: match.resource_occurrence,
      occurred_at: match.occurred_at,
      generation: match.channel_generation
    }

    check = fn ->
      Repo.transaction(fn -> Subs.verify_ticket_reads_in_transaction(ctx.late.id, [anchor]) end)
    end

    evidence = fn recipient ->
      Repo.transaction(fn ->
        Subs.ticket_subscription_evidence_in_transaction(
          match.resource_occurrence,
          scope,
          recipient
        )
      end)
    end

    reason = {:subscription, match.match_ref}

    assert {:ok, {:ok, %{^reason => %{authorized: true, revoked: false}}}} =
             evidence.(ctx.late.id)

    assert {:ok, {:ok, other}} = evidence.(ctx.actor.id)
    assert other == %{}

    assert {:ok, {:ok, proofs}} = check.()
    assert %{access: :public, eligibility: :eligible} = proofs[match.match_ref]

    cancel = %{
      input
      | action: :cancel,
        subscription_id: selected.subscription_id,
        revision: selected.revision
    }

    assert {:ok, %{current: nil}} =
             Subs.update_post(article, ctx.late, Ecto.UUID.generate(), cancel)

    assert {:ok, {:ok, proofs}} = check.()
    assert %{access: :public, eligibility: :terminated} = proofs[match.match_ref]

    assert {:ok, {:ok, %{^reason => %{authorized: false, revoked: true}}}} =
             evidence.(ctx.late.id)

    assert {:ok, _} = Repo.transact_result(fn -> Subs.ResourceEvents.deliver(match) end)
    assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.late.id, :notification, 10, nil)

    owner_cancel = %{
      cancel
      | subscription_id: owner_choice.subscription_id,
        revision: owner_choice.revision
    }

    assert {:ok, _} = Subs.update_post(article, ctx.owner, Ecto.UUID.generate(), owner_cancel)
    assert {:ok, _} = Repo.transact_result(fn -> Subs.ResourceEvents.deliver(owner_match) end)

    assert {:ok, %{entries: [%{id: ^owner_display}]}} =
             Messaging.inbox_page(ctx.owner.id, :notification, 10, nil)
  end

  test "关闭 Ticket 范围时原 Outbox 交付冻结名单到统一收件箱", ctx do
    Application.put_env(:groupher_server, :ticket_notice_joint, false)
    assert {:error, :event_hub_disabled} = EventHub.live_registry(:ticket_notice)
    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})

    assert {:ok, _} = comment(ctx, ctx.reader)
    command = Ecto.UUID.generate()
    previous = Application.fetch_env!(:groupher_server, :env)
    Application.put_env(:groupher_server, :env, :dev)

    try do
      assert {:ok, _} = publish(ctx, command)
    after
      Application.put_env(:groupher_server, :env, previous)
    end

    [_owner, reader] = events(command)
    assert NoticeFact.outbox_routes?(reader.expected_routes)
    assert {:ok, _} = comment(ctx, ctx.late)

    intent =
      Repo.one!(
        from(e in CMS.Outbox.Event,
          where:
            e.event == "ticket.inbox_delivery" and
              fragment("?->>'origin_ref' = ?", e.data, ^reader.id)
        )
      )

    job =
      Repo.one!(
        from(j in Oban.Job,
          where:
            j.worker == "GroupherServer.Jobs.CMSOutboxTicket" and
              fragment("?->>'event_id' = ?", j.args, ^intent.id)
        )
      )

    assert {:ok, :pass} = Jobs.CMSOutboxTicket.perform(job)
    assert {:ok, :pass} = Jobs.CMSOutboxTicket.perform(job)

    assert {:ok, %{entries: [%{read_ref: ref}]}} =
             Messaging.inbox_page(ctx.reader.id, :notification, 10, nil)

    assert {:ok, %{affected_count: 1}} = Messaging.confirm_inbox(ctx.reader.id, ref)
    assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.late.id, :notification, 10, nil)
  end

  test "候选正式装配由原命令唤醒并通过工作队列写统一收件箱", ctx do
    scopes = Application.fetch_env!(:groupher_server, :event_hub_live_scopes)
    Application.put_env(:groupher_server, :event_hub_live_scopes, [:ticket_notice])
    EventHub.install_registry!()

    assemblies = Application.get_env(:groupher_server, :event_hub_test_assemblies)

    Application.put_env(:groupher_server, :event_hub_test_assemblies, [
      EventHub.registry!().event_names,
      CMS.Articles.PostPublicationJoint.registry!().event_names
    ])

    on_exit(fn ->
      case assemblies do
        nil -> Application.delete_env(:groupher_server, :event_hub_test_assemblies)
        value -> Application.put_env(:groupher_server, :event_hub_test_assemblies, value)
      end

      Application.put_env(:groupher_server, :event_hub_live_scopes, scopes)
      EventHub.install_registry!()
    end)

    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})

    assert {:ok, _} = comment(ctx, ctx.reader)
    command = Ecto.UUID.generate()
    assert {:ok, _} = publish(ctx, command)
    [_owner, reader] = events(command)
    receipt = Repo.get_by!(CommandReceipt, command_id: command)

    wake =
      Repo.one!(
        from(j in Oban.Job,
          where:
            j.worker == "GroupherServer.Jobs.EventHubWake" and
              fragment("?->>'operation_ref' = ?", j.args, ^receipt.operation_ref)
        )
      )

    assert {:ok, _} = Jobs.EventHubWake.perform(wake)
    item = Repo.get_by!(Model.WorkItem, event_id: reader.id, listener_key: "ticket_notice")

    worker =
      Repo.one!(
        from(j in Oban.Job,
          where:
            j.worker == "GroupherServer.Jobs.EventHubConsume" and
              fragment("?->>'listener' = 'ticket_notice'", j.args) and
              fragment("?->>'partition' = ?", j.args, ^to_string(item.partition))
        )
      )

    assert {:ok, _} = Jobs.EventHubConsume.perform(worker)

    assert {:ok, %{entries: [%{read_ref: ref}]}} =
             Messaging.inbox_page(ctx.reader.id, :notification, 10, nil)

    assert {:ok, %{affected_count: 1}} = Messaging.confirm_inbox(ctx.reader.id, ref)
    assert {:ok, %{affected_count: 0}} = Messaging.confirm_inbox(ctx.reader.id, ref)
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

    assert {:ok, %{entries: [%{id: id}]}} =
             Messaging.inbox_page(ctx.reader.id, :notification, 10, nil)

    assert {:ok, %{url: url}} = Messaging.inbox_detail(ctx.reader.id, to_string(id))
    assert url == "/#{ctx.site.slug}/ticket/#{ticket.inner_id}"
    assert {:error, _} = Messaging.inbox_detail(ctx.late.id, to_string(id))
  end

  test "同一操作跨秒复验保留首次时间，评论与父 Post 双重关联只登记一次", ctx do
    {:ok, comment} = comment(ctx, ctx.reader)

    {:ok, linked} =
      CMS.Tickets.link_source(
        ctx.site,
        ctx.ticket.id,
        :comment,
        comment.id,
        ctx.ticket.workflow_version,
        ctx.actor,
        Ecto.UUID.generate()
      )

    command = Ecto.UUID.generate()
    assert {:ok, _} = publish(%{ctx | ticket: linked}, command)
    [_owner, reader] = events(command)
    operation = Ecto.UUID.generate()

    assert {:ok, :pass} =
             Repo.transact_result(fn ->
               assert {:ok, :pass} = NoticeFact.recheck(linked.id, operation)

               first =
                 Repo.get_by!(Model.Event, causation_id: reader.id, operation_ref: operation)

               Process.sleep(1_050)
               assert DateTime.compare(DateTime.utc_now(:second), first.occurred_at) == :gt
               assert {:ok, :pass} = NoticeFact.participant_changed(comment, :visible, operation)

               assert Repo.get_by!(Model.Event, causation_id: reader.id, operation_ref: operation) ==
                        first

               {:ok, :pass}
             end)

    assert {:ok, _} = CMS.Comments.delete_comment(comment, ctx.reader, Ecto.UUID.generate())

    checks =
      Repo.all(
        from(e in Model.Event,
          where: e.causation_id == ^reader.id and e.operation_ref != ^operation
        )
      )

    assert [check] = checks
    assert {:ok, [%{status: :completed}]} = consume(check)
    assert {:ok, %{notification: 0}} = NotificationRead.summary(ctx.reader.id)
  end

  test "原参与者删除评论后撤权，新增评论不能恢复旧通知", ctx do
    {:ok, comment} = comment(ctx, ctx.reader)
    command = Ecto.UUID.generate()
    assert {:ok, _} = publish(ctx, command)
    [_owner, reader] = events(command)
    assert {:ok, [%{status: :completed}]} = consume(reader)
    assert {:ok, %{notification: 1}} = NotificationRead.summary(ctx.reader.id)

    assert {:ok, %{entries: [%{read_ref: ref}]}} =
             Messaging.inbox_page(ctx.reader.id, :notification, 10, nil)

    assert {:ok, _} = CMS.Comments.delete_comment(comment, ctx.reader, Ecto.UUID.generate())
    assert {:ok, _} = comment(ctx, ctx.reader)
    assert {:ok, %{unread_total_count: 0}} = Messaging.inbox_summary(ctx.reader.id)
    assert {:error, _} = Messaging.confirm_inbox(ctx.reader.id, ref)
    check = Repo.get_by!(Model.Event, causation_id: reader.id)
    assert {:ok, [%{status: :completed}]} = consume(check)
    assert {:ok, %{notification: 0}} = NotificationRead.summary(ctx.reader.id)
  end

  test "原名单交付到统一读侧，独立发生逐条标读，拒绝跨收件人引用", ctx do
    {:ok, _} = comment(ctx, ctx.reader)
    command = Ecto.UUID.generate()
    assert {:ok, _} = publish(ctx, command)
    [_owner, reader] = events(command)
    assert {:ok, [%{status: :completed}]} = consume(reader)

    assert {:ok, %{entries: [%{read_ref: ref}]}} =
             Messaging.inbox_page(ctx.reader.id, :notification, 10, nil)

    assert {:error, _} = Messaging.confirm_inbox(ctx.late.id, ref)
    assert {:ok, %{unread_total_count: 1}} = Messaging.inbox_summary(ctx.reader.id)
    assert {:ok, %{affected_count: 1}} = Messaging.confirm_inbox(ctx.reader.id, ref)
    assert {:ok, %{unread_total_count: 0}} = Messaging.inbox_summary(ctx.reader.id)
    assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.late.id, :notification, 10, nil)
  end

  test "已交付 Ticket 的原理由代次与原事件不符时整批拒绝", ctx do
    command = Ecto.UUID.generate()
    assert {:ok, _} = publish(ctx, command)
    [owner] = events(command)
    assert {:ok, [%{status: :completed}]} = consume(owner)

    assert {:ok, %{entries: [%{read_ref: ref}]}} =
             Messaging.inbox_page(ctx.owner.id, :notification, 10, nil)

    query =
      from(r in "notice_reasons",
        where:
          r.type == "ticket" and
            r.instance_ref == ^("published:" <> owner.payload["occurrence_ref"])
      )

    assert {1, _} = Repo.update_all(query, [inc: [inbox_generation: 1]], prefix: "messaging")
    assert {:error, _} = Messaging.inbox_page(ctx.owner.id, :notification, 10, nil)
    assert {:error, _} = Messaging.inbox_summary(ctx.owner.id)
    assert {:error, _} = Messaging.confirm_inbox(ctx.owner.id, ref)
  end

  test "同一收件人的多条公开进展批量核验，首次发生独立展示", ctx do
    assert {:ok, _} = publish(ctx, Ecto.UUID.generate())

    for _ <- 1..3 do
      command = Ecto.UUID.generate()
      assert {:ok, _} = update(ctx, :public, nil, command)
      [event] = events(command)
      assert {:ok, [%{status: :completed}]} = consume(event)
    end

    {result, sample} =
      SqlCapture.capture("ticket", "viewer", fn ->
        Messaging.inbox_page(ctx.owner.id, :notification, 10, nil)
      end)

    assert {:ok, %{entries: entries}} = result
    assert length(entries) == 3
    assert {:ok, %{unread_total_count: 3}} = Messaging.inbox_summary(ctx.owner.id)

    if System.get_env("MEH04_SOURCE_SQL") == "1" do
      IO.inspect({SqlCapture.counts(sample.queries)["sql-count"], sample.elapsedUs},
        label: "ticket inbox SQL"
      )
    end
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

    assert {:error, :invalid_ticket_notice} =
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

  test "多角色超过 16 KB 时完整分页，源页缺失拒绝认领", ctx do
    post_id = ctx.post.id
    link = Repo.get_by!(CMS.Tickets.Model.Source, ticket_id: ctx.ticket.id)
    scope = Repo.get_by!(BindingInstance, article_id: post_id)
    roles = for id <- 1..205, do: [post_id, link.id, scope.id, "comment", id]
    assert byte_size(Jason.encode!(roles)) > 16_384
    assert {:ok, %{pages: pages, count: 205, digest: digest}} = NoticeFact.pages(roles)
    assert length(pages) == 3
    assert Enum.all?(pages, &(byte_size(Jason.encode!(%{basis: &1})) < 16_384))
    assert Enum.flat_map(pages, &Jason.decode!/1) == roles
    assert {:ok, %{pages: ^pages}} = NoticeFact.pages(Enum.reverse(roles))

    command = Ecto.UUID.generate()
    assert {:ok, _} = publish(ctx, command)
    [record] = events(command)

    assert {:ok, event} =
             EventHub.source_event(NoticeFact.registry!(), record.id, :ticket_noticed, 1)

    assert {:ok, canonical} = NoticeFact.audience(event.payload, event.meta)
    assert length(canonical) == 1

    # 独立序列化夹具仅验证存储，真实授权仍要求活动与名单一致。
    registry = NoticeFact.registry!()

    payload = %{
      event.payload
      | occurrence_ref: Ecto.UUID.generate(),
        basis: hd(pages),
        basis_count: 205,
        basis_digest: digest
    }

    assert {:ok, ^roles} =
             Repo.transact_result(fn ->
               assert {:ok, root} =
                        EventHub.persist(registry, :ticket_noticed, 1, payload, event.meta)

               assert {:error, :ticket_notice_pending} =
                        NoticeFact.audience(root.payload, root.meta)

               for {basis, number} <- Enum.with_index(tl(pages), 2) do
                 data = %{
                   origin_ref: root.id,
                   page: number,
                   recipient_id: root.payload.recipient_id,
                   basis: basis
                 }

                 assert {:ok, _} =
                          EventHub.persist(registry, :ticket_notice_basis, 1, data, %{
                            root.meta
                            | causation_id: root.id
                          })
               end

               NoticeFact.audience(root.payload, root.meta)
             end)

    assert {:error, :invalid_ticket_notice} =
             NoticeFact.audience(%{event.payload | basis_count: 205}, event.meta)
  end

  test "已展示收件人的后续页缺失时拒绝读，补齐后按原角色复核", ctx do
    {:ok, _} = comment(ctx, ctx.reader)
    command = Ecto.UUID.generate()
    assert {:ok, _} = publish(ctx, command)
    [_owner, record] = events(command)
    assert {:ok, [%{status: :completed}]} = consume(record)
    registry = NoticeFact.registry!()
    assert {:ok, original} = EventHub.source_event(registry, record.id, :ticket_noticed, 1)
    [live] = Jason.decode!(original.payload.basis)

    # 仅变更隔离夹具，原事件身份、真实名单角色、活动与命令均来自实际发布。
    missing = for id <- 1..96, do: [ctx.post.id, Ecto.UUID.generate(), 1, "comment", id]

    assert {:ok, %{pages: [first, second], count: 97, digest: digest}} =
             NoticeFact.pages([live | missing])

    payload =
      Map.merge(record.payload, %{"basis" => first, "basis_count" => 97, "basis_digest" => digest})

    {1, _} =
      Repo.update_all(from(e in Model.Event, where: e.id == ^record.id), set: [payload: payload])

    assert {:error, _} = Messaging.inbox_page(ctx.reader.id, :notification, 10, nil)
    assert {:error, _} = Messaging.inbox_summary(ctx.reader.id)

    assert {:ok, _} =
             Repo.transact_result(fn ->
               EventHub.persist(
                 registry,
                 :ticket_notice_basis,
                 1,
                 %{origin_ref: record.id, page: 2, recipient_id: ctx.reader.id, basis: second},
                 %{original.meta | causation_id: record.id}
               )
             end)

    assert {:ok, %{entries: [%{read_ref: ref}]}} =
             Messaging.inbox_page(ctx.reader.id, :notification, 10, nil)

    assert {:ok, %{affected_count: 1}} = Messaging.confirm_inbox(ctx.reader.id, ref)
  end

  test "多收件人按原名单逐人投递，重放不重复", ctx do
    participants =
      for _ <- 1..12 do
        {:ok, user} =
          db_insert(:user, login: "reader_" <> String.slice(Ecto.UUID.generate(), 0, 12))

        {:ok, _} = comment(ctx, user)
        user.id
      end

    command = Ecto.UUID.generate()
    publish_once = publication(ctx, command)
    {result, sql} = SqlCapture.capture("ticket", "publish", publish_once)
    assert {:ok, _} = result

    IO.inspect({SqlCapture.counts(sql.queries)["sql-count"], sql.elapsedUs},
      label: "ticket audience SQL"
    )

    records = events(command)

    assert Enum.map(records, & &1.payload["recipient_id"]) |> Enum.sort() ==
             Enum.sort([ctx.owner.id | participants])

    assert {:ok, _} = publish_once.()
    assert events(command) == records

    for event <- records do
      assert {:ok, [%{status: :completed}]} = consume(event)
      assert {:ok, %{notification: 1}} = NotificationRead.summary(event.payload["recipient_id"])
    end
  end

  test "停流后过期领取失效，恢复时按原资格重验", ctx do
    {:ok, comment} = comment(ctx, ctx.reader)
    command = Ecto.UUID.generate()
    assert {:ok, _} = publish(ctx, command)
    [_owner, reader] = events(command)
    registry = NoticeFact.registry!()
    assert {:ok, _} = EventHub.handoff(registry, reader.id, %{})
    work = Repo.get_by!(Model.WorkItem, event_id: reader.id)
    assert {:ok, first} = WorkItems.claim(work.id)
    assert {:ok, _} = CMS.Comments.delete_comment(comment, ctx.reader, Ecto.UUID.generate())

    Repo.update!(
      Ecto.Changeset.change(first, lease_until: DateTime.add(DateTime.utc_now(:second), -1))
    )

    assert {:ok, recovered} = WorkItems.claim(work.id)
    assert recovered.claim_generation == first.claim_generation + 1
    assert {:error, :stale_claim} = Runner.run(registry, :ticket_notice, [first])
    assert {:ok, [%{status: :completed}]} = Runner.run(registry, :ticket_notice, [recovered])
    assert {:ok, %{notification: 0}} = NotificationRead.summary(ctx.reader.id)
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
