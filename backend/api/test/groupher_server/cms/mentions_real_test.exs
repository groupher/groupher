defmodule GroupherServer.Test.CMS.MentionsRealTest do
  @moduledoc "真实命令调用 MG1，校验选版、关系与回滚。"
  use GroupherServer.TestMate, async: false

  alias CMS.Model.{ArticlePublic, ArticleBinding, CommentBody, CommunityAdmin}
  alias CMS.Model.Mentions.{Endpoint, Relation}
  alias CMS.Mentions

  setup do
    {community, post, attrs, actor} = mock_article(:post)
    {:ok, bob} = db_insert(:user)

    mention = %{
      "type" => "mention",
      "key" => "user:#{bob.login}",
      "children" => [%{"text" => bob.login}]
    }

    bag = mock_body_bag(Jason.encode!([%{"type" => "p", "children" => [mention, mention]}]))
    attrs = attrs |> Map.delete(:body) |> Map.put(:body_bag, bag)
    {:ok, community: community, post: post, attrs: attrs, bag: bag, actor: actor, bob: bob}
  end

  setup context do
    if context[:reference] do
      for key <- [
            :subs_community_commands,
            :post_publication_joint,
            :post_resource_joint,
            :post_comment_joint,
            :article_edit_mention_joint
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

    {:ok, %{}}
  end

  @tag :reference
  test "新增文章链接只冻结一个原引用实例，重复命令不增发", ctx do
    {:ok, site} = mock_community(ctx.actor)
    target_attrs = mock_attrs(:post, %{community_id: site.id, author: %{user: ctx.actor}})

    assert {:ok, %{article: target}} =
             CMS.Articles.create_and_publish_article(site, :post, target_attrs, ctx.actor,
               command_id: Ecto.UUID.generate()
             )

    alias GroupherServer.Subs
    article = %{target | community: site}

    assert {:ok, %{scope_ref: scope, current: nil}} =
             Subs.post_choice(article, ctx.bob, :post_reference)

    input = %{
      action: :select,
      option: :post_reference,
      scope_ref: scope,
      subscription_id: 0,
      revision: 0
    }

    assert {:ok, _} = Subs.update_post(article, ctx.bob, Ecto.UUID.generate(), input)
    {:ok, reader} = db_insert(:user)
    assert {:ok, _} = Subs.update_post(article, reader, Ecto.UUID.generate(), input)

    binding = Repo.get_by!(ArticleBinding, article_id: target.id, community_id: site.id)

    link = %{
      "type" => "a",
      "url" => "/#{site.slug}/post/#{binding.inner_id}",
      "children" => [%{"text" => "link"}]
    }

    mention = %{
      "type" => "mention",
      "key" => "user:#{ctx.bob.login}",
      "children" => [%{"text" => ctx.bob.login}]
    }

    body =
      mock_body_bag(
        Jason.encode!([%{"type" => "p", "id" => "p1", "children" => [link, link, mention]}])
      )

    attrs = mock_attrs(:post, %{community_id: site.id, author: %{user: ctx.actor}})
    attrs = attrs |> Map.delete(:body) |> Map.put(:body_bag, body)
    command = Ecto.UUID.generate()

    publish = fn ->
      CMS.Articles.create_and_publish_article(site, :post, attrs, ctx.actor, command_id: command)
    end

    assert {:ok, %{article: source}} = publish.()
    assert {:ok, _} = publish.()
    edge = Repo.get_by!(Relation, source_article_id: source.id, target_article_id: target.id)
    assert edge.occurrences_count == 2
    operation = Repo.get_by!(CMS.Model.CommandReceipt, command_id: command).operation_ref

    record =
      Repo.get_by!(GroupherServer.EventHub.Model.Event,
        type: "subs_reference_scan",
        operation_ref: operation
      )

    assert record.payload["origin_ref"] == edge.id
    registry = GroupherServer.Subs.ResourceEvents.registry!()

    assert {:ok, event} =
             GroupherServer.EventHub.source_event(registry, record.id, :subs_reference_scan, 1)

    assert {:ok, {:ok, :current}} =
             Repo.transaction(fn -> CMS.verify_reference_subscription_in_transaction(event) end)

    assert event.payload.occurrence_type == "publication"

    assert {:ok, {:ok, :completed}} =
             Repo.transaction(fn -> Subs.ResourceEvents.handle(event, nil) end)

    assert {:ok, {:ok, :completed}} =
             Repo.transaction(fn -> Subs.ResourceEvents.handle(event, nil) end)

    match = Repo.get_by!(Subs.Model.Match, source_event_id: record.id, recipient_id: ctx.bob.id)
    assert match.condition_option_type == :post_reference
    assert match.scope_ref == scope

    anchor = %{
      match_ref: match.match_ref,
      scope_ref: event.payload.source_scope,
      occurrence_ref: event.payload.snapshot_ref,
      occurrence_type: :publication,
      actor_id: ctx.actor.id,
      occurred_at: event.meta.occurred_at,
      generation: match.channel_generation
    }

    proof = fn ->
      Repo.transaction(fn -> Subs.verify_reference_reads_in_transaction(ctx.bob.id, [anchor]) end)
    end

    evidence = fn ->
      Repo.transaction(fn ->
        Subs.reference_subscription_evidence_in_transaction(
          operation,
          event.payload.source_scope,
          ctx.bob.id
        )
      end)
    end

    reason = {:subscription, match.match_ref}
    assert {:ok, {:ok, %{^reason => %{authorized: true}}}} = evidence.()
    assert {:ok, {:ok, proofs}} = proof.()

    assert %{access: :public, eligibility: :eligible, target_ref: source_id} =
             proofs[match.match_ref]

    assert source_id == source.id
    alias GroupherServer.Messaging
    deliver = fn -> Repo.transact_result(fn -> Subs.ResourceEvents.deliver(match) end) end
    assert {:ok, _} = deliver.()
    assert {:ok, _} = deliver.()

    assert {:ok, %{entries: [%{id: display}]}} =
             Messaging.inbox_page(ctx.bob.id, :mention, 10, nil)

    assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.bob.id, :notification, 10, nil)
    assert {:ok, %{url: url}} = Messaging.inbox_detail(ctx.bob.id, to_string(display))
    assert url =~ "/post/"
    assert {:error, _} = Messaging.inbox_detail(ctx.actor.id, to_string(display))

    only = Repo.get_by!(Subs.Model.Match, source_event_id: record.id, recipient_id: reader.id)
    assert {:ok, _} = Repo.transact_result(fn -> Subs.ResourceEvents.deliver(only) end)

    assert {:ok, %{entries: [%{id: only_display}]}} =
             Messaging.inbox_page(reader.id, :notification, 10, nil)

    assert {:ok, %{url: ^url}} = Messaging.inbox_detail(reader.id, to_string(only_display))

    change = Ecto.UUID.generate()

    assert {:ok, {:ok, _}} =
             Repo.transaction(fn -> Subs.MatchRechecks.review_changed(source.id, 0, change) end)

    review_registry = CMS.Articles.PostPublicationJoint.registry!()

    review =
      Repo.get_by!(GroupherServer.EventHub.Model.Event,
        type: "subs_match_recheck_scope",
        operation_ref: change
      )

    assert {:ok, scope_event} =
             GroupherServer.EventHub.source_event(
               review_registry,
               review.id,
               :subs_match_recheck_scope,
               1
             )

    assert {:ok, {:ok, :completed}} =
             Repo.transaction(fn -> Subs.MatchRechecks.handle(scope_event, nil) end)

    item =
      Repo.get_by!(GroupherServer.EventHub.Model.Event,
        type: "subs_match_recheck",
        causation_id: review.id,
        suboperation_ref: match.match_ref
      )

    assert item.payload["match_ref"] == match.match_ref

    forged = %{event | payload: %{event.payload | snapshot_ref: Ecto.UUID.generate()}}

    assert {:ok, {:error, :reference_scope_unverified}} =
             Repo.transaction(fn -> CMS.verify_reference_subscription_in_transaction(forged) end)

    edit = fn next_body ->
      work =
        Repo.get_by!(CMS.Model.ArticleWorkingCopy, article_id: source.id, scope_type: :default)

      head = Repo.get!(ArticlePublic, source.id)

      assert {:ok, saved} =
               CMS.Articles.save_working_copy(
                 source,
                 site,
                 work.id,
                 %{body_bag: next_body},
                 work.revision,
                 ctx.actor,
                 Ecto.UUID.generate()
               )

      assert {:ok, _} =
               CMS.Articles.publish_article(
                 source,
                 site,
                 %{working_copy_id: work.id, revision: saved.revision},
                 head.snapshot_id,
                 ctx.actor,
                 Ecto.UUID.generate()
               )
    end

    mention_body =
      mock_body_bag(Jason.encode!([%{"type" => "p", "id" => "p1", "children" => [mention]}]))

    edit.(mention_body)

    assert {:ok, {:ok, :terminated}} =
             Repo.transaction(fn -> CMS.verify_reference_subscription_in_transaction(event) end)

    assert {:ok, {:ok, %{^reason => %{authorized: false, revoked: true}}}} = evidence.()
    assert {:ok, {:ok, proofs}} = proof.()
    assert %{access: :terminated} = proofs[match.match_ref]
    assert {:ok, _} = deliver.()

    assert {:ok, %{entries: [%{id: ^display}]}} =
             Messaging.inbox_page(ctx.bob.id, :mention, 10, nil)

    assert {:ok, %{entries: []}} = Messaging.inbox_page(reader.id, :notification, 10, nil)
    assert {:ok, _} = Repo.transact_result(fn -> Subs.ResourceEvents.deliver(only) end)
    assert {:ok, %{entries: []}} = Messaging.inbox_page(reader.id, :notification, 10, nil)

    assert Repo.exists?(
             from(e in GroupherServer.EventHub.Model.Event,
               where:
                 e.type == "subs_match_recheck_scope" and
                   fragment("? ->> 'scope_ref' = ?", e.payload, ^edge.id)
             )
           )

    edit.(mock_body_bag(mock_rich_text("Removed")))
    assert {:ok, _} = deliver.()
    assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.bob.id, :mention, 10, nil)
    edit.(body)
    renewed = Repo.get_by!(Relation, source_article_id: source.id, target_article_id: target.id)
    refute renewed.id == edge.id

    assert {:ok, {:ok, :terminated}} =
             Repo.transaction(fn -> CMS.verify_reference_subscription_in_transaction(event) end)

    next =
      Repo.get_by!(GroupherServer.EventHub.Model.Event,
        type: "subs_reference_scan",
        business_key: Jason.encode!([renewed.id, "first"])
      )

    assert {:ok, next_event} =
             GroupherServer.EventHub.source_event(registry, next.id, :subs_reference_scan, 1)

    assert next_event.payload.occurrence_type == "edit"

    assert {:ok, :completed} =
             Repo.transact_result(fn -> Subs.ResourceEvents.handle(next_event, nil) end)

    next_match =
      Repo.get_by!(Subs.Model.Match, source_event_id: next.id, recipient_id: ctx.bob.id)

    assert {:ok, :mention} =
             Repo.transact_result(fn -> Subs.ResourceEvents.deliver(next_match) end)

    assert {:ok, %{entries: [%{id: edit_display}]}} =
             Messaging.inbox_page(ctx.bob.id, :mention, 10, nil)

    refute edit_display == display
    assert {:ok, %{url: ^url}} = Messaging.inbox_detail(ctx.bob.id, to_string(edit_display))

    edit.(mock_body_bag(Jason.encode!([%{"type" => "p", "id" => "p1", "children" => [link]}])))

    assert {:ok, :notification} =
             Repo.transact_result(fn -> Subs.ResourceEvents.deliver(next_match) end)

    assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.bob.id, :mention, 10, nil)

    assert {:ok, %{entries: [%{id: ^edit_display}]}} =
             Messaging.inbox_page(ctx.bob.id, :notification, 10, nil)

    assert {:ok, _} = deliver.()

    assert {:ok, %{entries: [%{id: ^edit_display}]}} =
             Messaging.inbox_page(ctx.bob.id, :notification, 10, nil)
  end

  @tag :reference
  test "跨社区引用按同次来源去重，异步重查逐项撤销并拒绝旧投递", ctx do
    alias GroupherServer.{EventHub, Messaging, Subs}
    alias EventHub.Model.Event

    {:ok, site} = mock_community(ctx.actor)
    {:ok, peer} = mock_community(ctx.actor)
    sites = [site, peer]

    targets =
      for site <- sites do
        attrs = mock_attrs(:post, %{community_id: site.id, author: %{user: ctx.actor}})

        assert {:ok, %{article: post}} =
                 CMS.Articles.create_and_publish_article(site, :post, attrs, ctx.actor,
                   command_id: Ecto.UUID.generate()
                 )

        article = %{post | community: site}
        assert {:ok, %{scope_ref: scope}} = Subs.post_choice(article, ctx.bob, :post_reference)

        selection = %{
          action: :select,
          option: :post_reference,
          scope_ref: scope,
          subscription_id: 0,
          revision: 0
        }

        assert {:ok, %{current: _}} =
                 Subs.update_post(article, ctx.bob, Ecto.UUID.generate(), selection)

        binding = Repo.get_by!(ArticleBinding, article_id: post.id, community_id: site.id)

        link = %{
          "type" => "a",
          "url" => "/#{site.slug}/post/#{binding.inner_id}",
          "children" => [%{"text" => "link"}]
        }

        {article, link}
      end

    [{local, first}, {remote, second}] = targets

    body =
      mock_body_bag(
        Jason.encode!([%{"type" => "p", "id" => "p1", "children" => [first, second, second]}])
      )

    attrs = mock_attrs(:post, %{community_id: site.id, author: %{user: ctx.actor}})
    attrs = attrs |> Map.delete(:body) |> Map.put(:body_bag, body)
    command = Ecto.UUID.generate()

    assert {:ok, %{article: source}} =
             CMS.Articles.create_and_publish_article(site, :post, attrs, ctx.actor,
               command_id: command
             )

    operation = Repo.get_by!(CMS.Model.CommandReceipt, command_id: command).operation_ref

    scans =
      Repo.all(
        from(e in Event,
          where:
            e.type == "subs_reference_scan" and
              e.operation_ref == ^operation
        )
      )

    assert length(scans) == 2
    assert MapSet.new(scans, & &1.payload["target_ref"]) == MapSet.new([local.id, remote.id])
    registry = Subs.ResourceEvents.registry!()

    for scan <- scans do
      consume_reference(scan, registry, :isolated_subs_resource)
    end

    matches =
      Repo.all(
        from(m in Subs.Model.Match,
          where:
            m.operation_ref == ^operation and
              m.recipient_id == ^ctx.bob.id and m.condition_option_type == :post_reference
        )
      )

    assert length(matches) == 2
    remote_match = Enum.find(matches, &(&1.target_ref == remote.id))
    local_match = Enum.find(matches, &(&1.target_ref == local.id))

    for match <- [remote_match, local_match] do
      event =
        Repo.get_by!(Event, type: "subs_post_resource_matched", suboperation_ref: match.match_ref)

      consume_reference(event, registry, :isolated_subs_resource)
    end

    assert {:ok, %{entries: [%{id: display, read_ref: ref}]}} =
             Messaging.inbox_page(ctx.bob.id, :notification, 10, nil)

    assert {:ok, %{unread_total_count: 1}} = Messaging.inbox_summary(ctx.bob.id)

    reason_state = fn ->
      Repo.all(
        from(r in "notice_reasons",
          where:
            r.type == "subscription" and r.instance_ref in ^Enum.map(matches, & &1.match_ref),
          select: {r.instance_ref, is_nil(r.revoked_at)}
        ),
        prefix: "messaging"
      )
      |> Map.new()
    end

    assert reason_state.() == %{local_match.match_ref => true, remote_match.match_ref => true}
    assert {:ok, %{url: url}} = Messaging.inbox_detail(ctx.bob.id, to_string(display))
    binding = Repo.get_by!(ArticleBinding, article_id: source.id, community_id: site.id)
    assert url =~ "/#{site.slug}/post/#{binding.inner_id}"
    assert {:error, _} = Messaging.confirm_inbox(ctx.actor.id, ref)

    assert {:ok, _} =
             CMS.Articles.mirror(site, remote.id, [], ctx.actor, peer, Ecto.UUID.generate())

    close_command = Ecto.UUID.generate()
    assert {:ok, :done} = CMS.Articles.unmirror(peer, remote.id, ctx.actor, close_command)
    change = Repo.get_by!(CMS.Model.CommandReceipt, command_id: close_command).operation_ref

    root =
      Repo.get_by!(Event,
        type: "subs_match_recheck_scope",
        operation_ref: change,
        suboperation_ref: "binding"
      )

    assert {:ok, %{entries: [%{id: ^display}]}} =
             Messaging.inbox_page(ctx.bob.id, :notification, 10, nil)

    recheck = CMS.Articles.PostPublicationJoint.registry!()
    consume_reference(root, recheck, :isolated_subs_recheck)

    item =
      Repo.get_by!(Event,
        type: "subs_match_recheck",
        causation_id: root.id,
        suboperation_ref: remote_match.match_ref
      )

    assert item.payload["match_ref"] == remote_match.match_ref
    consume_reference(item, recheck, :isolated_subs_recheck)
    assert reason_state.() == %{local_match.match_ref => true, remote_match.match_ref => false}

    assert {:ok, %{entries: [%{id: ^display}]}} =
             Messaging.inbox_page(ctx.bob.id, :notification, 10, nil)

    work = Repo.get_by!(CMS.Model.ArticleWorkingCopy, article_id: source.id, scope_type: :default)
    head = Repo.get!(ArticlePublic, source.id)

    assert {:ok, saved} =
             CMS.Articles.save_working_copy(
               source,
               site,
               work.id,
               %{body_bag: mock_body_bag(mock_rich_text("Removed"))},
               work.revision,
               ctx.actor,
               Ecto.UUID.generate()
             )

    assert {:ok, _} =
             CMS.Articles.publish_article(
               source,
               site,
               %{working_copy_id: work.id, revision: saved.revision},
               head.snapshot_id,
               ctx.actor,
               Ecto.UUID.generate()
             )

    scope =
      Repo.one!(
        from(e in Event,
          where:
            e.type == "subs_match_recheck_scope" and
              fragment("? ->> 'scope_ref' = ?", e.payload, ^local_match.occurrence_ref)
        )
      )

    consume_reference(scope, recheck, :isolated_subs_recheck)
    child = Repo.get_by!(Event, type: "subs_match_recheck", causation_id: scope.id)
    consume_reference(child, recheck, :isolated_subs_recheck)

    for match <- matches do
      assert {:ok, _} = Repo.transact_result(fn -> Subs.ResourceEvents.deliver(match) end)
    end

    assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.bob.id, :notification, 10, nil)
    assert {:ok, %{unread_total_count: 0}} = Messaging.inbox_summary(ctx.bob.id)
    assert reason_state.() == %{local_match.match_ref => false, remote_match.match_ref => false}
    assert {:error, _} = Messaging.inbox_detail(ctx.bob.id, to_string(display))
    assert {:error, _} = Messaging.confirm_inbox(ctx.bob.id, ref)
  end

  defp consume_reference(event, registry, listener) do
    alias GroupherServer.EventHub
    assert {:ok, _} = EventHub.handoff(registry, event.id, %{})

    work =
      Repo.get_by!(EventHub.Model.WorkItem,
        event_id: event.id,
        listener_key: Atom.to_string(listener)
      )

    assert {:ok, claim} = EventHub.WorkItems.claim(work.id)
    assert {:ok, [%{status: :completed}]} = EventHub.Runner.run(registry, listener, [claim])
  end

  test "停写副本按当前选版试算，保留连续实例且不登记新通知", ctx do
    assert {:ok, %{article: article}} =
             CMS.Articles.create_and_publish_article(ctx.community, :post, ctx.attrs, ctx.actor,
               command_id: Ecto.UUID.generate()
             )

    binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: ctx.community.id)

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               ctx.community,
               :post,
               binding.inner_id,
               ctx.bag,
               ctx.actor,
               Ecto.UUID.generate()
             )

    public = Repo.get!(ArticlePublic, article.id) |> Repo.preload(snapshot: :body)
    assert {:ok, current} = CMS.Comments.Persist.preload_full_body(comment)

    evidence = fn ->
      {Repo.all(CMS.Model.Mentions.Receipt), Repo.aggregate(CMS.Outbox.Event, :count),
       Repo.aggregate(GroupherServer.EventHub.Model.Event, :count),
       Repo.aggregate(Oban.Job, :count)}
    end

    before = evidence.()
    post_edge = Repo.get_by!(Relation, source_article_id: article.id)
    comment_edge = Repo.get_by!(Relation, source_comment_id: comment.id)

    assert {:error, :dry_run} =
             Repo.transact_result(fn ->
               assert {:ok, scope} = Mentions.Query.active_scope(binding)
               operation = Ecto.UUID.generate()

               assert {:ok, post} =
                        Mentions.Projection.article(public, public.snapshot, scope, operation)

               assert {:ok, reply} = Mentions.Projection.comment(current, scope, operation)
               assert {:ok, [^post_edge]} = Mentions.Query.current(post.selection_key)
               assert {:ok, [^comment_edge]} = Mentions.Query.current(reply.selection_key)

               {thread, id, origin, _} = post.selection_key

               assert {:error, :stale_mention_selection} =
                        Mentions.Query.lock_selection({thread, id, origin, Ecto.UUID.generate()})

               {type, id, origin, version} = reply.selection_key

               assert {:error, :stale_mention_selection} =
                        Mentions.Query.lock_selection({type, id, origin, version + 1})

               assert {:error, :stale_mention_selection} =
                        Mentions.Query.lock_selection(
                          {type, id, %{origin | instance_id: origin.instance_id + 1}, version}
                        )

               for {selection, edge} <- [{post, post_edge}, {reply, comment_edge}] do
                 assert {:ok, _} = Mentions.Query.lock_selection(selection.selection_key)
                 assert {:ok, targets} = Mentions.Query.targets(selection)

                 assert {:ok, %{removed: [], current: [^edge]}} =
                          Mentions.Persist.sync(selection, [edge], targets)

                 # 模拟空目标图，仅试算结构和位置，禁止将新标识认领为历史实例。
                 Repo.delete!(edge)

                 assert {:ok, %{removed: [], current: [rebuilt]}} =
                          Mentions.Persist.sync(selection, [], targets)

                 refute rebuilt.id == edge.id
                 assert rebuilt.positions == edge.positions
                 assert rebuilt.target_user_id == edge.target_user_id
                 assert rebuilt.source_binding_ref == edge.source_binding_ref
                 assert rebuilt.snapshot_id == edge.snapshot_id
                 assert rebuilt.comment_version == edge.comment_version
                 assert rebuilt.comment_body_hash == edge.comment_body_hash
               end

               assert evidence.() == before
               {:error, :dry_run}
             end)

    assert Repo.get_by!(Relation, source_article_id: article.id) == post_edge
    assert Repo.get_by!(Relation, source_comment_id: comment.id) == comment_edge
    assert evidence.() == before
  end

  test "文章创建并发布后立即可反查，命令重放不重写，回滚撤销选版与边", ctx do
    command_id = Ecto.UUID.generate()

    invoke = fn ->
      CMS.Articles.create_and_publish_article(ctx.community, :post, ctx.attrs, ctx.actor,
        command_id: command_id
      )
    end

    assert {:error, {:abort, id}} =
             Repo.transact_result(fn ->
               assert {:ok, %{article: source}} = invoke.()
               assert_article(ctx, source.id)
               {:error, {:abort, source.id}}
             end)

    refute Repo.get(ArticlePublic, id)
    refute Repo.get_by(Relation, source_article_id: id)
    assert {:ok, %{article: source}} = invoke.()
    row = assert_article(ctx, source.id)
    assert {:ok, _} = invoke.()
    assert ^row = Repo.get!(Relation, row.id)
  end

  test "创建、回复和编辑用命令返回的正文，删除再加换实例", ctx do
    binding =
      Repo.get_by!(ArticleBinding, article_id: ctx.post.id, community_id: ctx.community.id)

    {parent, create_count} =
      measure(fn ->
        {:ok, comment} =
          CMS.Comments.create_comment(
            ctx.community,
            :post,
            binding.inner_id,
            ctx.bag,
            ctx.actor,
            Ecto.UUID.generate()
          )

        comment
      end)

    {reply, reply_count} =
      measure(fn ->
        {:ok, comment} =
          CMS.Comments.reply_comment(parent, ctx.bag, ctx.actor, Ecto.UUID.generate())

        comment
      end)

    assert {_, 1, _} = create_count
    assert {_, 1, _} = reply_count
    IO.inspect({create_count, reply_count}, label: "F5 create and reply")

    assert {:ok, %{entries: rows}} =
             Mentions.mentioned_by(ctx.community.slug, {:user, ctx.bob.id})

    assert length(rows) == 2
    assert Enum.all?(rows, &(&1.occurrences_count == 2))
    old = Repo.get_by!(Relation, source_comment_id: reply.id)

    assert {:error, :abort} =
             Repo.transact_result(fn ->
               assert {:ok, _} =
                        CMS.Comments.update_comment(
                          reply,
                          mock_comment("removed references"),
                          1,
                          ctx.actor,
                          Ecto.UUID.generate()
                        )

               refute Repo.get(Relation, old.id)
               {:error, :abort}
             end)

    assert Repo.get_by!(CommentBody, comment_id: reply.id).version == 1
    assert Repo.get!(Relation, old.id).id == old.id

    assert {:ok, _} =
             CMS.Comments.update_comment(
               reply,
               mock_comment("removed references"),
               1,
               ctx.actor,
               Ecto.UUID.generate()
             )

    refute Repo.get(Relation, old.id)

    {{:ok, _}, edit_count} =
      measure(fn ->
        CMS.Comments.update_comment(reply, ctx.bag, 2, ctx.actor, Ecto.UUID.generate())
      end)

    assert {_, 1, _} = edit_count
    IO.inspect(edit_count, label: "F5 edit")

    new = Repo.get_by!(Relation, source_comment_id: reply.id)
    refute old.id == new.id
    assert new.comment_version == 3
    assert {:ok, _} = CMS.Comments.delete_comment(reply, ctx.actor, Ecto.UUID.generate())
    refute Repo.get(Relation, new.id)
    refute Repo.get_by(Endpoint, type: :comment, comment_id: reply.id)
  end

  test "解绑原绑定撤销原评论出边", ctx do
    assert {:ok, other} = mock_community(ctx.actor)

    assert {:ok, _} =
             CMS.Articles.mirror(
               other,
               ctx.post.id,
               [],
               ctx.actor,
               ctx.community,
               Ecto.UUID.generate()
             )

    binding =
      Repo.get_by!(ArticleBinding, article_id: ctx.post.id, community_id: ctx.community.id)

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               ctx.community,
               :post,
               binding.inner_id,
               ctx.bag,
               ctx.actor,
               Ecto.UUID.generate()
             )

    assert Repo.get_by!(Relation, source_comment_id: comment.id).source_binding_ref

    assert {:ok, :done} =
             CMS.Articles.unmirror(ctx.community, ctx.post.id, ctx.actor, Ecto.UUID.generate())

    refute Repo.get_by(Relation, source_comment_id: comment.id)
  end

  test "Doc 队列发布选定快照，编辑回滚保留公开头和原关系", ctx do
    {_, doc, _, _} = mock_article(:doc, ctx.community, ctx.actor)

    update = fn bag ->
      CMS.Seeds.Docs.update(
        ctx.community,
        doc.id,
        %{title: "Doc with references", body_bag: bag},
        ctx.actor,
        Ecto.UUID.generate()
      )
    end

    assert {:ok, _} = update.(ctx.bag)
    row = assert_article(ctx, doc.id)

    assert {:error, :abort} =
             Repo.transact_result(fn ->
               assert {:ok, _} = update.(mock_body_bag(mock_rich_text("clean doc")))
               refute Repo.get(Relation, row.id)
               {:error, :abort}
             end)

    assert Repo.get!(ArticlePublic, doc.id).snapshot_id == row.snapshot_id
    assert Repo.get!(Relation, row.id).id == row.id
  end

  test "Ticket 选择原快照，发布失败时草稿和引用共同回退", ctx do
    grants =
      Map.new(
        ~w(ticket.create ticket.link_source ticket.read_internal ticket.update ticket.transition ticket.assign ticket.manage_case ticket.manage_visibility),
        &{&1, true}
      )

    member =
      Repo.get_by(CommunityAdmin, user_id: ctx.actor.id, community_id: ctx.community.id) ||
        %CommunityAdmin{}

    member
    |> CommunityAdmin.changeset(%{
      user_id: ctx.actor.id,
      community_id: ctx.community.id,
      permissions: Map.merge(member.permissions || %{}, grants)
    })
    |> Repo.insert_or_update!()

    assert {:ok, %{article: post}} =
             CMS.Articles.create_and_publish_article(ctx.community, :post, ctx.attrs, ctx.actor,
               command_id: Ecto.UUID.generate()
             )

    assert {:ok, ticket} =
             CMS.Tickets.create_from_post(
               ctx.community,
               post.id,
               %{title: "Referenced ticket", digest: "Draft summary"},
               ctx.actor,
               Ecto.UUID.generate()
             )

    assert {:ok, draft} = CMS.Tickets.internal_ticket(ctx.community, ticket.id, ctx.actor)

    run = fn ->
      CMS.Tickets.publish(
        ctx.community,
        ticket.id,
        "Approved",
        draft.working_copy_revision,
        draft.lifecycle_version,
        draft.workflow_version,
        ctx.actor,
        Ecto.UUID.generate(),
        CMS.Tickets.Publication.preview_anchor(ctx.community, ticket.id)
      )
    end

    assert {:error, :abort} =
             Repo.transact_result(fn ->
               assert {:ok, _} = run.()
               assert_article(ctx, ticket.id)
               {:error, :abort}
             end)

    refute Repo.get(ArticlePublic, ticket.id)
    refute Repo.get_by(Relation, source_article_id: ticket.id)
    assert {:ok, _} = run.()
    assert_article(ctx, ticket.id)
    refute Repo.get_by(CMS.Model.Mentions.Receipt, source_ref: ticket.id)
  end

  defp measure(fun) do
    ref = make_ref()
    caller = self()
    decode = [:groupher_server, :front_desk, :project, :decode]
    sql = Repo.config()[:telemetry_prefix] ++ [:query]

    :ok =
      :telemetry.attach_many(
        ref,
        [decode, sql],
        fn event, _, _, _ ->
          if self() == caller, do: send(caller, {ref, event})
        end,
        nil
      )

    try do
      {elapsed, value} = :timer.tc(fun)
      {queries, decodes} = counts(ref, decode, 0, 0)
      {value, {queries, decodes, elapsed}}
    after
      :telemetry.detach(ref)
    end
  end

  defp counts(ref, decode, queries, decodes) do
    receive do
      {^ref, ^decode} -> counts(ref, decode, queries, decodes + 1)
      {^ref, _} -> counts(ref, decode, queries + 1, decodes)
    after
      0 -> {queries, decodes}
    end
  end

  defp assert_article(ctx, id) do
    row = Repo.get_by!(Relation, source_article_id: id)
    assert row.snapshot_id == Repo.get!(ArticlePublic, id).snapshot_id
    assert row.occurrences_count == 2
    assert row.target_user_id == ctx.bob.id
    refute Repo.get_by(Endpoint, article_id: id)

    assert {:ok, %{entries: edges}} =
             Mentions.mentioned_by(ctx.community.slug, {:user, ctx.bob.id})

    assert Enum.any?(edges, &(&1.id == row.id))
    row
  end
end
