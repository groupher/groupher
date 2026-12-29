defmodule GroupherServer.Test.Subs.PrivatePublicationJoint do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, EventHub, Subs}
  alias CMS.Articles.PostPublicationScan
  alias CMS.Model.PostPublication
  alias EventHub.Model.Event

  test "私有 QA 的成员本人可编辑、删除，作者可采纳，回复可重放" do
    {:ok, owner} = db_insert(:user)
    {:ok, author} = db_insert(:user)
    {:ok, member} = db_insert(:user)
    {:ok, site} = mock_community(owner)
    params = %{action: :private, user_id: 0, member_id: 0, boundary: 0}

    assert {:ok, _} = CMS.update_private_membership(site, owner, Ecto.UUID.generate(), params)

    for {user, boundary} <- [{author, 1}, {member, 2}] do
      grant = %{params | action: :grant, user_id: user.id, boundary: boundary}
      assert {:ok, _} = CMS.update_private_membership(site, owner, Ecto.UUID.generate(), grant)
    end

    attrs =
      mock_attrs(:post, %{community_id: site.id, author: %{user: author}})
      |> Map.put(:cat, :qa)
      |> Map.delete(:body)
      |> Map.put(:body_bag, mock_body_bag(mock_rich_text("private QA")))

    assert {:ok, %{article: post}} =
             CMS.Articles.create_and_publish_article(site, :post, attrs, author,
               command_id: Ecto.UUID.generate()
             )

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               site,
               :post,
               article_inner_id(post, site),
               mock_comment("private answer"),
               member,
               Ecto.UUID.generate()
             )

    path = comment_path(site, post, :post, comment)
    args = %{comment: path, commandId: Ecto.UUID.generate(), body: mock_comment("reply")}
    owner_conn = simu_conn(:user, owner)
    member_conn = simu_conn(:user, member)
    author_conn = simu_conn(:user, author)

    assert mutation_error?(member_conn, S.Comment.m(:accept_solution), args)
    assert mutation_error?(simu_conn(:guest), S.Comment.m(:reply_comment), args)

    reply = gq_mutation(owner_conn, S.Comment.m(:reply_comment), args)
    assert %{"comment" => %{"innerId" => _}} = reply
    assert reply == gq_mutation(owner_conn, S.Comment.m(:reply_comment), args)

    assert Repo.aggregate(from(c in CMS.Model.Comment, where: c.article_id == ^post.id), :count) ==
             2

    block =
      Repo.insert!(%CMS.Model.CommentReviewBlock{
        comment_id: comment.id,
        type: :ai_suspect_hold,
        source_ref: "private-answer-#{comment.id}",
        source: :request,
        applied_at: DateTime.utc_now(:second)
      })

    assert mutation_error?(member_conn, S.Comment.m(:update_comment), args)
    Repo.delete!(block)

    edit = %{args | commandId: Ecto.UUID.generate(), body: mock_comment("updated answer")}

    assert %{"comment" => %{"body" => %{"html" => html}}} =
             gq_mutation(member_conn, S.Comment.m(:update_comment), edit)

    assert html =~ "updated answer"

    assert %{"isSolution" => true} =
             gq_mutation(author_conn, S.Comment.m(:accept_solution), %{
               args
               | commandId: Ecto.UUID.generate()
             })

    assert %{"comment" => %{"innerId" => _}} =
             gq_mutation(member_conn, S.Comment.m(:delete_comment), %{
               args
               | commandId: Ecto.UUID.generate()
             })
  end

  test "原私有首发固定成员，撤销后原发生不能重新授予" do
    keys = [:event_hub_live_scopes, :event_hub_live_topics]
    previous = Enum.map(keys, &{&1, Application.fetch_env(:groupher_server, &1)})

    on_exit(fn ->
      Enum.each(previous, fn
        {key, {:ok, value}} -> Application.put_env(:groupher_server, key, value)
        {key, :error} -> Application.delete_env(:groupher_server, key)
      end)

      EventHub.install_registry!()
    end)

    Application.put_env(:groupher_server, :event_hub_live_scopes, [
      :direct_mentions,
      :post_subscriptions,
      :search
    ])

    Application.put_env(:groupher_server, :event_hub_live_topics, true)
    registry = EventHub.install_registry!()
    {:ok, owner} = db_insert(:user)
    {:ok, reader} = db_insert(:user)
    {:ok, site} = mock_community(owner)
    params = %{action: :private, user_id: 0, member_id: 0, boundary: 0}

    assert {:ok, %{boundary: 1}} =
             CMS.update_private_membership(site, owner, Ecto.UUID.generate(), params)

    grant = %{params | action: :grant, user_id: reader.id, boundary: 1}

    assert {:ok, %{boundary: 2, receipt: %{"member_id" => member_id}}} =
             CMS.update_private_membership(site, owner, Ecto.UUID.generate(), grant)

    select = %{action: :select, subscription_id: 0, revision: 0}
    assert {:ok, _} = Subs.update_community(site, reader, Ecto.UUID.generate(), select)

    attrs =
      mock_attrs(:post, %{community_id: site.id, author: %{user: owner}}) |> Map.put(:cat, :qa)

    attrs =
      attrs |> Map.delete(:body) |> Map.put(:body_bag, mock_body_bag(mock_rich_text("first")))

    assert {:ok, %{article: post}} =
             CMS.Articles.create_and_publish_article(site, :post, attrs, owner,
               command_id: Ecto.UUID.generate()
             )

    fact = Repo.get_by!(PostPublication, target_ref: post.id)
    article = %{post | community: site}

    request = Map.merge(select, %{scope_ref: fact.scope_ref, option: :post_reference})
    assert {:ok, _} = Subs.update_post(article, reader, Ecto.UUID.generate(), request)

    link = %{
      "type" => "a",
      "url" => "/#{site.slug}/post/#{article_inner_id(post, site)}",
      "children" => [%{"text" => "reference"}]
    }

    body = mock_body_bag(Jason.encode!([%{"type" => "p", "id" => "ref", "children" => [link]}]))
    {:ok, writer} = db_insert(:user)

    assert {:ok, %{boundary: 3}} =
             CMS.update_private_membership(site, owner, Ecto.UUID.generate(), %{
               grant
               | user_id: writer.id,
                 boundary: 2
             })

    source_attrs = mock_attrs(:post, %{community_id: site.id, author: %{user: writer}})
    source_attrs = source_attrs |> Map.delete(:body) |> Map.put(:body_bag, body)
    command = Ecto.UUID.generate()

    assert {:ok, _} =
             CMS.Articles.create_and_publish_article(site, :post, source_attrs, writer,
               command_id: command
             )

    operation = Repo.get_by!(CMS.Model.CommandReceipt, command_id: command).operation_ref
    event = Repo.get_by!(Event, type: "subs_reference_scan", operation_ref: operation)
    assert event.payload["private_boundary"] == 3
    assert {:ok, scan} = EventHub.source_event(registry, event.id, :subs_reference_scan, 1)

    assert {:ok, {:ok, :completed}} =
             Repo.transaction(fn -> Subs.ResourceEvents.handle(scan, nil) end)

    reference = Repo.get_by!(Subs.Model.Match, source_event_id: event.id, recipient_id: reader.id)
    assert reference.member_id == member_id

    anchor = %{
      match_ref: reference.match_ref,
      scope_ref: scan.payload.source_scope,
      occurrence_ref: scan.payload.snapshot_ref,
      occurrence_type: :publication,
      actor_id: writer.id,
      occurred_at: scan.meta.occurred_at,
      generation: reference.channel_generation
    }

    read = fn recipient, credential ->
      Repo.transaction(fn ->
        Subs.verify_reference_reads_in_transaction(recipient, [credential])
      end)
    end

    assert {:ok, {:ok, proofs}} = read.(reader.id, anchor)
    assert %{eligibility: :eligible} = proofs[reference.match_ref]
    assert {:ok, {:error, :resource_unverified}} = read.(writer.id, anchor)

    assert {:ok, {:error, :resource_unverified}} =
             read.(reader.id, %{anchor | scope_ref: fact.scope_ref})

    assert {:ok, {:error, :resource_unverified}} =
             read.(reader.id, %{anchor | actor_id: owner.id})

    assert {:ok, {:ok, _}} = Repo.transaction(fn -> Subs.ResourceEvents.deliver(reference) end)

    assert {:ok, %{entries: [%{id: _}]}} =
             GroupherServer.Messaging.inbox_page(reader.id, :notification, 10, nil)

    assert {:ok, _} =
             Subs.update_post(article, reader, Ecto.UUID.generate(), %{
               request
               | action: :cancel,
                 subscription_id: reference.subscription_id,
                 revision: 1
             })

    assert {:ok, {:ok, _}} = Repo.transaction(fn -> Subs.ResourceEvents.deliver(reference) end)

    request = Map.merge(select, %{scope_ref: fact.scope_ref, option: :post_solution})
    assert {:ok, _} = Subs.update_post(article, reader, Ecto.UUID.generate(), request)

    comment_request = %{request | option: :post_comment}

    assert {:ok, %{current: selected}} =
             Subs.update_post(article, reader, Ecto.UUID.generate(), comment_request)

    command = Ecto.UUID.generate()

    {:ok, reviewer} = db_insert(:user)

    %CMS.Model.CommunityAdmin{}
    |> CMS.Model.CommunityAdmin.changeset(%{
      user_id: reviewer.id,
      community_id: site.id,
      permissions: %{"review.decide" => true}
    })
    |> Repo.insert!()

    decide = fn action, command ->
      CMS.decide_review_target(
        "article:#{post.id}",
        "community:#{site.id}",
        action,
        reviewer,
        command
      )
    end

    assert {:ok, _} = decide.(:reject, Ecto.UUID.generate())

    mention = %{
      "type" => "mention",
      "key" => "user:#{reader.login}",
      "children" => [%{"text" => reader.login}]
    }

    content =
      mock_body_bag(Jason.encode!([%{"type" => "p", "id" => "m1", "children" => [mention]}]))

    assert {:ok, _} =
             CMS.Comments.create_comment(
               site,
               :post,
               article_inner_id(post, site),
               content,
               owner,
               command
             )

    operation = Repo.get_by!(CMS.Model.CommandReceipt, command_id: command).operation_ref
    refute Repo.get_by(Event, type: "subs_post_resource_scan", operation_ref: operation)
    refute Repo.get_by(Event, type: "post_comment_noticed", operation_ref: operation)
    approval = Ecto.UUID.generate()
    assert {:ok, _} = decide.(:approve, approval)
    assert {:ok, _} = decide.(:approve, approval)
    operation = Repo.get_by!(CMS.Model.CommandReceipt, command_id: approval).operation_ref
    event = Repo.get_by!(Event, type: "subs_post_resource_scan", operation_ref: operation)
    assert event.payload["private_boundary"] == 3
    assert {:ok, scan} = EventHub.source_event(registry, event.id, :subs_post_resource_scan, 1)

    assert {:ok, {:ok, :completed}} =
             Repo.transaction(fn -> Subs.ResourceEvents.handle(scan, nil) end)

    comment_match =
      Repo.get_by!(Subs.Model.Match, source_event_id: event.id, recipient_id: reader.id)

    assert comment_match.member_id == member_id
    direct = Repo.get_by!(Event, type: "post_comment_noticed", operation_ref: operation)
    assert direct.payload["private_member_id"] == member_id
    assert {:ok, notice} = EventHub.source_event(registry, direct.id, :post_comment_noticed, 1)
    callback = %{item_key: Jason.encode!([:target, :user, [reader.id]])}

    assert {:ok, {:ok, :completed}} =
             Repo.transaction(fn -> CMS.Comments.NoticeDelivery.handle(notice, callback) end)

    assert {:ok, {:ok, _}} =
             Repo.transaction(fn -> Subs.ResourceEvents.deliver(comment_match) end)

    assert {:ok, %{entries: [%{id: row_id}]}} =
             GroupherServer.Messaging.inbox_page(reader.id, :mention, 10, nil)

    assert {:ok, %{entries: []}} =
             GroupherServer.Messaging.inbox_page(reader.id, :notification, 10, nil)

    cancel = %{
      comment_request
      | action: :cancel,
        subscription_id: selected.subscription_id,
        revision: selected.revision
    }

    assert {:ok, %{current: nil}} =
             Subs.update_post(article, reader, Ecto.UUID.generate(), cancel)

    assert {:ok, {:ok, _}} =
             Repo.transaction(fn -> Subs.ResourceEvents.deliver(comment_match) end)

    assert {:ok, %{entries: [%{id: ^row_id, read_ref: ref}]}} =
             GroupherServer.Messaging.inbox_page(reader.id, :mention, 10, nil)

    assert {:ok, _} = GroupherServer.Messaging.confirm_inbox(reader.id, ref)

    assert {:ok, %{entries: [%{read: true}]}} =
             GroupherServer.Messaging.inbox_page(reader.id, :mention, 10, nil)

    attrs = mock_attrs(:post, %{community_id: site.id, author: %{user: reader}})

    assert {:ok, %{article: authored}} =
             CMS.Articles.create_and_publish_article(site, :post, attrs, reader,
               command_id: Ecto.UUID.generate()
             )

    authored = %{authored | community: site}
    assert {:ok, %{scope_ref: scope}} = Subs.post_choice(authored, reader, :post_comment)
    role_request = %{comment_request | scope_ref: scope}

    assert {:ok, %{current: role_choice}} =
             Subs.update_post(authored, reader, Ecto.UUID.generate(), role_request)

    role_command = Ecto.UUID.generate()

    assert {:ok, _} =
             CMS.Comments.create_comment(
               site,
               :post,
               article_inner_id(authored, site),
               mock_comment("direct role"),
               owner,
               role_command
             )

    role_operation =
      Repo.get_by!(CMS.Model.CommandReceipt, command_id: role_command).operation_ref

    event = Repo.get_by!(Event, type: "subs_post_resource_scan", operation_ref: role_operation)
    assert {:ok, scan} = EventHub.source_event(registry, event.id, :subs_post_resource_scan, 1)

    assert {:ok, {:ok, :completed}} =
             Repo.transaction(fn -> Subs.ResourceEvents.handle(scan, nil) end)

    role_match =
      Repo.get_by!(Subs.Model.Match, source_event_id: event.id, recipient_id: reader.id)

    assert {:ok, {:ok, _}} = Repo.transaction(fn -> Subs.ResourceEvents.deliver(role_match) end)
    role = Repo.get_by!(Event, type: "post_comment_noticed", operation_ref: role_operation)
    assert role.payload["private_member_id"] == member_id
    assert {:ok, direct_role} = EventHub.source_event(registry, role.id, :post_comment_noticed, 1)

    assert {:ok, {:ok, :completed}} =
             Repo.transaction(fn -> CMS.Comments.NoticeDelivery.handle(direct_role, callback) end)

    assert {:ok, %{entries: [%{id: role_id}]}} =
             GroupherServer.Messaging.inbox_page(reader.id, :notification, 10, nil)

    revoke_role = %{
      role_request
      | action: :cancel,
        subscription_id: role_choice.subscription_id,
        revision: role_choice.revision
    }

    assert {:ok, %{current: nil}} =
             Subs.update_post(authored, reader, Ecto.UUID.generate(), revoke_role)

    assert {:ok, {:ok, _}} = Repo.transaction(fn -> Subs.ResourceEvents.deliver(role_match) end)

    assert {:ok, %{entries: [%{id: ^role_id}]}} =
             GroupherServer.Messaging.inbox_page(reader.id, :notification, 10, nil)

    command = Ecto.UUID.generate()
    body = mock_comment("private")

    create = fn ->
      CMS.Comments.create_comment(
        site,
        :post,
        article_inner_id(post, site),
        body,
        reader,
        command
      )
    end

    assert {:ok, comment} = create.()
    assert {:ok, %{id: id}} = create.()
    assert id == comment.id
    solution_command = Ecto.UUID.generate()
    assert {:error, _} = CMS.Comments.accept_solution(comment, reader, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Comments.accept_solution(comment, owner, solution_command)

    event =
      Repo.get_by!(Event,
        type: "subs_post_solution_scan",
        suboperation_ref: "first",
        operation_ref:
          Repo.get_by!(CMS.Model.CommandReceipt, command_id: solution_command).operation_ref
      )

    assert event.payload["private_boundary"] == 3
    assert {:ok, scan} = EventHub.source_event(registry, event.id, :subs_post_solution_scan, 1)

    assert {:ok, {:ok, :completed}} =
             Repo.transaction(fn -> Subs.ResourceEvents.handle(scan, nil) end)

    solution_match =
      Repo.get_by!(Subs.Model.Match, source_event_id: event.id, recipient_id: reader.id)

    assert solution_match.member_id == member_id

    assert {:ok, {:ok, _}} =
             Repo.transaction(fn -> Subs.ResourceEvents.deliver(solution_match) end)

    root = Repo.get_by!(Event, type: "post_first_visible", operation_ref: fact.operation_ref)
    assert {:ok, source} = EventHub.source_event(registry, root.id, :post_first_visible, 1)
    assert {:ok, {:ok, :completed}} = Repo.transaction(fn -> PostPublicationScan.run(source) end)
    match = Repo.get_by!(Subs.Model.Match, source_event_id: root.id, recipient_id: reader.id)
    assert match.member_id == member_id
    assert match.private_boundary == 2
    assert {:ok, :eligible} = Subs.verify_membership(match, fact)
    delivery = Repo.get_by!(Event, type: "subs_match_created", suboperation_ref: match.match_ref)
    assert {:ok, event} = EventHub.source_event(registry, delivery.id, :subs_match_created, 1)

    assert {:ok, {:ok, :completed}} =
             Repo.transaction(fn -> Subs.MatchEvents.handle(event, nil) end)

    revoked = %{grant | action: :revoke, member_id: member_id, boundary: 3}

    assert {:ok, %{boundary: 4}} =
             CMS.update_private_membership(site, owner, Ecto.UUID.generate(), revoked)

    assert {:error, _} = create.()

    recheck = Repo.get_by!(Event, type: "subs_match_recheck_scope", suboperation_ref: "member")

    assert {:ok, scope_event} =
             EventHub.source_event(registry, recheck.id, :subs_match_recheck_scope, 1)

    assert {:ok, {:ok, :completed}} =
             Repo.transaction(fn -> Subs.MatchRechecks.handle(scope_event, nil) end)

    item = recheck_item!(registry, recheck.id, match.match_ref)

    assert {:ok, check} = EventHub.source_event(registry, item.id, :subs_match_recheck, 1)

    assert {:ok, {:ok, :completed}} =
             Repo.transaction(fn -> Subs.MatchRechecks.handle(check, nil) end)

    assert {:ok, %{boundary: 5}} =
             CMS.update_private_membership(site, owner, Ecto.UUID.generate(), %{
               grant
               | boundary: 4
             })

    assert {:ok, %{current: nil}} = Subs.post_choice(article, reader, :post_reference)
    assert {:ok, {:ok, proofs}} = read.(reader.id, anchor)
    assert %{access: :terminated, eligibility: :terminated} = proofs[reference.match_ref]

    assert {:ok, {:ok, :terminated}} =
             Repo.transaction(fn -> Subs.ResourceEvents.delivery_eligibility(reference) end)

    assert {:ok, %{current: nil}} = Subs.post_choice(article, reader, :post_comment)

    assert {:ok, %{entries: []}} =
             GroupherServer.Messaging.inbox_page(reader.id, :mention, 10, nil)

    assert {:ok, {:ok, :completed}} =
             Repo.transaction(fn -> CMS.Comments.NoticeDelivery.handle(notice, callback) end)

    assert {:ok, %{entries: []}} =
             GroupherServer.Messaging.inbox_page(reader.id, :mention, 10, nil)

    assert {:ok, {:ok, :terminated}} =
             Repo.transaction(fn -> Subs.ResourceEvents.delivery_eligibility(comment_match) end)

    assert {:ok, {:ok, _}} =
             Repo.transaction(fn -> Subs.ResourceEvents.deliver(comment_match) end)

    assert {:ok, %{entries: []}} =
             GroupherServer.Messaging.inbox_page(reader.id, :notification, 10, nil)

    assert {:ok, %{current: nil}} = Subs.post_choice(article, reader, :post_solution)

    assert {:ok, {:ok, :terminated}} =
             Repo.transaction(fn -> Subs.ResourceEvents.delivery_eligibility(solution_match) end)

    assert {:ok, _} = Subs.update_community(site, reader, Ecto.UUID.generate(), select)
    assert {:error, _} = Subs.verify_membership(match, fact)
    assert {:ok, {:ok, :completed}} = Repo.transaction(fn -> PostPublicationScan.run(source) end)

    assert {:ok, {:ok, :completed}} =
             Repo.transaction(fn -> Subs.MatchEvents.handle(event, nil) end)

    assert ^match =
             Repo.get_by!(Subs.Model.Match, source_event_id: root.id, recipient_id: reader.id)
  end

  defp recheck_item!(registry, parent, ref) do
    case Repo.get_by(Event,
           type: "subs_match_recheck",
           causation_id: parent,
           suboperation_ref: ref
         ) do
      nil ->
        page = Repo.get_by!(Event, type: "subs_match_recheck_page", causation_id: parent)

        assert {:ok, event} =
                 EventHub.source_event(registry, page.id, :subs_match_recheck_page, 1)

        assert {:ok, {:ok, :completed}} =
                 Repo.transaction(fn -> Subs.MatchRechecks.handle(event, nil) end)

        recheck_item!(registry, page.id, ref)

      item ->
        item
    end
  end
end
