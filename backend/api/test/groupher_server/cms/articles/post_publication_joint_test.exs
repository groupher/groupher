Code.require_file("../../../support/subs_match_registry.exs", __DIR__)

Code.require_file("../../../support/subs_post_recovery.exs", __DIR__)

defmodule GroupherServer.Test.CMS.Articles.PostPublicationJointTest do
  use GroupherServer.TestMate, async: false

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{Accounts, EventHub, Jobs, Messaging, Performance, ReviewBot, Subs}
  alias Accounts.Model.User
  alias Messaging.{DeliveryRoute, DeliveryStore}
  alias CMS.Articles.{PostPublicationJoint, PostPublicationScan}
  alias CMS.Model.{ArticleEvent, BindingInstance, CommandReceipt, PostPublication}
  alias CMS.Model.Mentions.{Receipt, Relation}
  alias EventHub.Model.{Event, WorkItem}
  alias EventHub.{Runner, WorkItems}
  alias Messaging.NotificationRead
  alias Performance.SqlCapture
  alias ReviewBot.Model.ReviewBotConfig
  alias Subs.Model.{Match, RuleDomain}
  alias Subs.Persist.Matches
  alias Test.Subs.{MatchRegistry, PostRecovery}

  setup tags do
    for {key, value} <- [
          post_publication_joint: true,
          subs_community_commands: true,
          event_hub_signals: false,
          event_hub_test_assemblies: [
            EventHub.registry!().event_names,
            PostPublicationJoint.registry!().event_names,
            PostRecovery.registry!().event_names,
            CMS.Comments.NoticeFact.registry!().event_names,
            CMS.Tickets.NoticeFact.registry!().event_names,
            CMS.RequestFacts.registry!().event_names,
            Subs.ResourceEvents.registry!().event_names
          ]
        ] do
      old = Application.fetch_env(:groupher_server, key)
      Application.put_env(:groupher_server, key, value)

      on_exit(fn ->
        case old do
          {:ok, value} -> Application.put_env(:groupher_server, key, value)
          :error -> Application.delete_env(:groupher_server, key)
        end
      end)
    end

    if tags[:committed], do: %{}, else: fixture()
  end

  defp fixture do
    {:ok, author} = scan_user()
    {:ok, reader} = scan_user()
    {:ok, community} = scan_community(author)

    assert {:ok, %{current: rule}} =
             Subs.update_community(community, reader, Ecto.UUID.generate(), %{
               action: :select,
               subscription_id: 0,
               revision: 0
             })

    mention = %{
      "type" => "mention",
      "key" => "user:#{reader.login}",
      "children" => [%{"text" => reader.login}]
    }

    body = mock_body_bag(Jason.encode!([%{"type" => "p", "children" => [mention, mention]}]))
    attrs = mock_attrs(:post, %{community_id: community.id, author: %{user: author}})
    attrs = attrs |> Map.delete(:body) |> Map.put(:body_bag, body)
    %{author: author, reader: reader, community: community, attrs: attrs, rule: rule}
  end

  describe "直接提及站内原始证明" do
    setup do
      key = :direct_preferences
      previous = Application.fetch_env(:groupher_server, key)
      Application.put_env(:groupher_server, key, true)

      on_exit(fn ->
        case previous do
          {:ok, value} -> Application.put_env(:groupher_server, key, value)
          :error -> Application.delete_env(:groupher_server, key)
        end
      end)

      :ok
    end

    test "补扫交接后停流，租约到期再唤醒且旧领取不能提交", f do
      start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})
      assert {:ok, _} = set_direct(f.reader, Ecto.UUID.generate(), true, 0)
      {fact, root} = scan_source(f)
      registry = PostPublicationJoint.registry!()
      event = Repo.get_by!(Event, type: "post_direct_requested", causation_id: root.id)
      assert event.dispatch_status == :pending
      assert {:ok, _} = Jobs.EventHubWake.wake(registry)

      jobs =
        from(j in Oban.Job,
          where:
            j.worker == "GroupherServer.Jobs.EventHubConsume" and
              j.queue == "event_hub_isolated" and j.args["listener"] == "isolated_post_direct" and
              j.args["partition"] == 0
        )

      job = Repo.one!(jobs)
      assert {:ok, _} = Jobs.EventHubWake.wake(registry)
      assert Repo.one!(jobs).id == job.id

      assert %{"partition" => 0, "isolated" => true} = job.args

      item = Repo.get_by!(WorkItem, event_id: event.id, listener_key: "isolated_post_direct")
      assert {:ok, lost} = WorkItems.claim(item.id)
      assert {:ok, 0} = Jobs.EventHubConsume.consume(registry, job)
      assert {:ok, %{mention: 0}} = NotificationRead.summary(f.reader.id)

      Repo.update!(
        Ecto.Changeset.change(lost, lease_until: DateTime.add(DateTime.utc_now(:second), -1))
      )

      assert {:error, :stale_claim} = Runner.run(registry, :isolated_post_direct, [lost])
      assert {:ok, roles} = EventHub.sweep(registry)
      assert %{listener: "isolated_post_direct", partition: 0, isolated: true} in roles
      assert {:ok, 1} = Jobs.EventHubConsume.consume(registry, job)
      assert {:ok, 0} = Jobs.EventHubConsume.consume(registry, job)
      assert {:error, :stale_claim} = Runner.run(registry, :isolated_post_direct, [lost])
      current = Repo.get!(WorkItem, item.id)
      assert current.status == :completed
      assert current.claim_generation == lost.claim_generation + 1
      assert {:ok, %{mention: 1, notification: 0}} = NotificationRead.summary(f.reader.id)

      assert {:ok, [%{shape: "single"}]} =
               Messaging.NotificationStore.page(f.reader.id, 10, "mention")

      assert [] == matches(fact)
    end

    test "撤销先消费，原发布与订阅晚到只保留订阅依据", f do
      assert {:ok, _} = set_direct(f.reader, Ecto.UUID.generate(), true, 0)
      {registry, fact, subscription} = inbox_work(f)

      original =
        Repo.get_by!(Event,
          type: "post_direct_requested",
          causation_id: subscription.causation_id
        )

      revoked = remove_direct(f, fact)
      assert revoked.causation_id == original.id

      for event <- [revoked, original] do
        assert {:ok, handoff} = EventHub.handoff(registry, event.id, %{})

        assert {:ok, [%WorkItem{status: :completed}]} =
                 EventHub.consume(registry, :isolated_post_direct, 0, 1)

        assert {:ok, ^handoff} = EventHub.handoff(registry, event.id, %{})
        assert {:ok, %{mention: 0, notification: 1}} = NotificationRead.summary(f.reader.id)
      end

      assert {:ok, [%WorkItem{status: :completed}]} = inbox_next(registry)
      assert {:ok, []} = Messaging.NotificationStore.page(f.reader.id, 10, "mention")

      assert {:ok, [%{shape: "single", unread: true}]} =
               Messaging.NotificationStore.page(f.reader.id, 10)
    end

    test "原渠道缺证有界退避，撤销后新任务可以独立收敛", f do
      {registry, fact, subscription} = inbox_work(f)
      simulate_missing_channel(f.reader)

      original =
        Repo.get_by!(Event,
          type: "post_direct_requested",
          causation_id: subscription.causation_id
        )

      assert {:ok, _} = EventHub.handoff(registry, original.id, %{})

      for attempt <- 1..8 do
        assert {:ok,
                [%WorkItem{attempts: ^attempt, last_error_code: "direct_evidence_pending"} = item]} =
                 EventHub.consume(registry, :isolated_post_direct, 0, 1)

        assert {:ok, []} = EventHub.consume(registry, :isolated_post_direct, 0, 1)

        if attempt < 8 do
          assert item.status == :pending

          Repo.update!(
            Ecto.Changeset.change(item, available_at: DateTime.add(DateTime.utc_now(:second), -1))
          )
        else
          assert item.status == :failed
        end
      end

      assert {:ok, %{mention: 0, notification: 0}} = NotificationRead.summary(f.reader.id)
      revoked = remove_direct(f, fact)
      assert {:ok, _} = EventHub.handoff(registry, revoked.id, %{})

      assert {:ok, [%WorkItem{status: :completed}]} =
               EventHub.consume(registry, :isolated_post_direct, 0, 1)

      assert {:ok, [%WorkItem{status: :completed}]} = inbox_next(registry)
      assert {:ok, %{mention: 0, notification: 1}} = NotificationRead.summary(f.reader.id)
    end

    test "原绑定关闭后，范围终止先到也能阻止原提及任务复活", f do
      assert {:ok, _} = set_direct(f.reader, Ecto.UUID.generate(), true, 0)
      registry = PostPublicationJoint.registry!()
      {fact, root} = scan_source(f)
      original = Repo.get_by!(Event, type: "post_direct_requested", causation_id: root.id)
      assert {:ok, _} = move(f, community_without_domain(f.author), fact)
      closed = Repo.get_by!(Event, type: "post_direct_scope_closed", causation_id: original.id)

      assert closed.operation_ref ==
               Repo.get!(BindingInstance, fact.scope_ref).close_operation_ref

      for event <- [closed, original] do
        assert {:ok, _} = EventHub.handoff(registry, event.id, %{})

        assert {:ok, [%WorkItem{status: :completed}]} =
                 EventHub.consume(registry, :isolated_post_direct, 0, 1)
      end

      assert {:ok, %{mention: 0, notification: 0}} = NotificationRead.summary(f.reader.id)
      assert {:ok, []} = Messaging.NotificationStore.page(f.reader.id, 10, "mention")

      assert Repo.exists?(
               from(n in "notice_facts",
                 where:
                   n.occurrence_ref == ^fact.occurrence_ref and
                     n.recipient_id == ^f.reader.id and not is_nil(n.withdrawn_at)
               ),
               prefix: "messaging"
             )
    end

    test "本人设置与真实首发、重复提及、终止及连续代次", f do
      command = Ecto.UUID.generate()
      assert {:ok, first} = set_direct(f.reader, command, true, 0)
      assert {:ok, ^first} = set_direct(f.reader, command, true, 0)
      assert {:error, _} = set_direct(f.reader, command, false, 0)
      assert {:error, _} = set_direct(f.reader, Ecto.UUID.generate(), false, 0)

      assert {:error, _} =
               GroupherServer.Messaging.DirectPreferences.authorize_in_transaction(
                 f.reader,
                 {:direct_preferences, f.author.id}
               )

      id = Ecto.UUID.generate()
      assert {:ok, post} = publish(f, id)
      {fact, _, edge, receipt} = evidence(f, post.id, id)
      assert edge.occurrences_count == 2
      post_id = {fact.occurrence_ref, fact.scope_ref, f.reader.id}

      assert {:ok, %{^post_id => [^receipt]}} =
               CMS.publication_mention_receipts([{fact, f.reader.id}])

      key = {fact.occurrence_ref, fact.scope_ref, receipt.instance_id, f.reader.id}
      assert {:ok, %{^key => {:enabled, {1, 1}}}} = direct([{fact, receipt}])
      assert {:ok, _} = set_direct(f.reader, Ecto.UUID.generate(), false, 1)
      assert {:ok, %{^key => :terminated}} = direct([{fact, receipt}])
      assert {:ok, _} = set_direct(f.reader, Ecto.UUID.generate(), true, 2)
      assert {:ok, ^first} = set_direct(f.reader, command, true, 0)
      assert {:ok, %{^key => :terminated}} = direct([{fact, receipt}])
      assert {:ok, _} = publish(f, id)
      assert {:ok, %{^key => :terminated}} = direct([{fact, receipt}])
    end

    test "首发站内读批量核对原 R 与 Match，隐藏和恢复沿用原范围", f do
      assert {:ok, _} = set_direct(f.reader, Ecto.UUID.generate(), true, 0)
      registry = PostPublicationJoint.registry!()
      {fact, root} = scan_source(f)
      assert {:ok, _} = EventHub.handoff(registry, root.id, %{})
      assert {:ok, [%WorkItem{status: :completed}]} = scan_next(registry)
      assert [%Match{} = match] = matches(fact)

      assert %Receipt{} =
               receipt =
               Repo.get_by(Receipt,
                 occurrence_ref: fact.occurrence_ref,
                 recipient_id: f.reader.id
               )

      row = %{
        notice_id: 1,
        actor_id: f.author.id,
        occurrence: {"publication", fact.occurrence_ref},
        scope: {"binding", fact.scope_ref},
        occurred_at: fact.occurred_at,
        reasons: [
          {"mention", receipt.instance_id, 1},
          {"subscription", match.match_ref, match.channel_generation}
        ]
      }

      read = fn rows ->
        Repo.transact_result(fn -> CMS.Articles.PostInboxAccess.proofs(f.reader.id, rows) end)
      end

      {result, sample} = SqlCapture.capture("joint", "p1-read", fn -> read.([row]) end)
      assert {:ok, {ids, _, %{1 => location}}} = result
      assert ids == MapSet.new([1])
      assert location.community == f.community.slug
      assert location.thread == :post

      {batch, batched} =
        SqlCapture.capture("joint", "p1-read-batch", fn ->
          read.(Enum.map(1..51, &%{row | notice_id: &1}))
        end)

      assert {:ok, {ids, _, _}} = batch
      assert MapSet.size(ids) == 51

      assert SqlCapture.counts(sample.queries)["select-count"] ==
               SqlCapture.counts(batched.queries)["select-count"]

      IO.inspect({SqlCapture.counts(sample.queries), sample.elapsedUs, batched.elapsedUs},
        label: "P1 inbox 1/51"
      )

      assert {:error, :unavailable} =
               read.([%{row | reasons: [{"mention", Ecto.UUID.generate(), 1}]}])

      delivery =
        Repo.get_by!(Event, type: "subs_match_created", suboperation_ref: match.match_ref)

      assert {:ok, _} = EventHub.handoff(registry, delivery.id, %{})
      assert {:ok, [%WorkItem{status: :completed}]} = inbox_next(registry)

      assert {:ok, %{entries: [%{id: id, read_ref: token}]}} =
               Messaging.inbox_page(f.reader.id, :mention, 10, nil)

      assert {:ok, %{title: title, url: url}} =
               Messaging.inbox_detail(f.reader.id, Integer.to_string(id))

      assert title == location.title
      assert url == "/#{location.community}/post/#{location.inner_id}"
      assert {:error, _} = Messaging.inbox_detail(f.author.id, Integer.to_string(id))
      assert {:ok, %{unread_total_count: 1}} = Messaging.inbox_summary(f.reader.id)
      assert {:ok, %{affected_count: 1}} = Messaging.confirm_inbox(f.reader.id, token)
      assert {:ok, %{unread_total_count: 0}} = Messaging.inbox_summary(f.reader.id)

      article = Repo.get!(CMS.Model.Article, fact.target_ref)
      assert {:ok, item} = CMS.Articles.trash(article, f.author, community: f.community)
      assert {:ok, {ids, _, %{}}} = read.([row])
      assert MapSet.size(ids) == 0
      _ = restore_with_scan(f, item, root)
      assert {:ok, {ids, _, %{1 => ^location}}} = read.([row])
      assert ids == MapSet.new([1])

      _ = remove_direct(f, fact)
      assert {:ok, {ids, _, _}} = read.([%{row | reasons: [hd(row.reasons)]}])
      assert MapSet.size(ids) == 0
      assert {:ok, {ids, _, _}} = read.([row])
      assert ids == MapSet.new([1])
    end

    test "隐藏期间直接提及偏好关开，恢复不复活原渠道代次", f do
      assert {:ok, _} = set_direct(f.reader, Ecto.UUID.generate(), true, 0)
      command = Ecto.UUID.generate()
      assert {:ok, post} = publish(f, command)
      {fact, root, _, receipt} = evidence(f, post.id, command)
      key = {fact.occurrence_ref, fact.scope_ref, receipt.instance_id, f.reader.id}
      assert {:ok, %{^key => {:enabled, {1, 1}}}} = direct([{fact, receipt}])
      article = Repo.get!(CMS.Model.Article, post.id)
      assert {:ok, item} = CMS.Articles.trash(article, f.author, community: f.community)
      assert {:ok, _} = set_direct(f.reader, Ecto.UUID.generate(), false, 1)
      assert {:ok, _} = set_direct(f.reader, Ecto.UUID.generate(), true, 2)
      recovered = restore_with_scan(f, item, root)
      assert {:ok, _} = EventHub.handoff(PostRecovery.registry!(), recovered.id, %{})
      assert {:ok, [%WorkItem{status: :completed}]} = run_recovery(recovered)
      assert {:ok, %{^key => :terminated}} = direct([{fact, receipt}])
      assert [%Match{recipient_id: id}] = matches(fact)
      assert id == f.reader.id
    end

    test "同一收件人多个原 R 批量读取与事务回滚", f do
      assert {:ok, _} = set_direct(f.reader, Ecto.UUID.generate(), true, 0)

      create = fn ->
        {:ok, author} = scan_user()
        {:ok, community} = scan_community(author)
        attrs = Map.merge(f.attrs, %{community_id: community.id, author: %{user: author}})
        source = %{f | author: author, community: community, attrs: attrs}
        command = Ecto.UUID.generate()
        assert {:ok, post} = publish(source, command)
        {fact, _, _, receipt} = evidence(source, post.id, command)
        {fact, receipt}
      end

      pairs = Enum.map(1..3, fn _ -> create.() end)

      counts =
        for batch <- [Enum.take(pairs, 1), pairs] do
          {{:ok, results}, sql} = SqlCapture.capture("direct", "batch", fn -> direct(batch) end)
          assert map_size(results) == length(batch)
          assert Enum.all?(Map.values(results), &(&1 == {:enabled, {1, 1}}))
          count = SqlCapture.counts(sql.queries)["sql-count"]
          IO.inspect({length(batch), count, sql.elapsedUs}, label: "direct batch")
          count
        end

      assert [count, count] = counts
      assert {:error, {fact, receipt}} = Repo.transact_result(fn -> {:error, create.()} end)
      refute Repo.get_by(PostPublication, occurrence_ref: fact.occurrence_ref)
      refute Repo.get_by(Receipt, instance_id: receipt.instance_id)

      refute Repo.get_by(GroupherServer.Messaging.DirectPreferences.Proof,
               occurrence_ref: fact.occurrence_ref
             )
    end

    for first <- [:settings, :publication] do
      @tag committed: true
      test "设置与发布按收件人串行，先提交 #{first}" do
        Sandbox.unboxed_run(Repo, fn ->
          f = fixture()
          parent = self()
          command = Ecto.UUID.generate()
          settings = fn -> set_direct(f.reader, Ecto.UUID.generate(), true, 0) end
          publication = fn -> publish(f, command) end

          {before, later} =
            if unquote(first) == :settings,
              do: {settings, publication},
              else: {publication, settings}

          holder =
            connection_task(:holder, fn ->
              Repo.transact_result(fn ->
                result = before.()
                hold(parent, :locked)
                result
              end)
            end)

          assert_receive {:holder, holder_db}, 5000
          assert_receive {:locked, pid}, 5000
          waiter = connection_task(:waiter, later)
          assert_receive {:waiter, waiter_db}, 5000

          try do
            assert blocked_by?(waiter_db, holder_db)
          after
            send(pid, :commit)
          end

          assert {:ok, _} = Task.await(holder, 10000)
          assert {:ok, _} = Task.await(waiter, 10000)
          operation = Repo.get_by!(CommandReceipt, command_id: command).operation_ref
          post = Repo.get_by!(PostPublication, operation_ref: operation)
          {fact, root, _, receipt} = evidence(f, post.target_ref, command)

          try do
            assert {:ok, results} = direct([{fact, receipt}])
            assert Map.values(results) == [{:enabled, {1, 1}}]
          after
            Repo.delete_all(
              from(p in GroupherServer.Messaging.DirectPreferences.Proof,
                where: p.occurrence_ref == ^fact.occurrence_ref
              )
            )

            Repo.delete_all(
              from(p in GroupherServer.Messaging.DirectPreferences.Preference,
                where: p.recipient_id == ^f.reader.id
              )
            )

            clear_scan_events(fact, root)
          end
        end)
      end
    end

    for first <- [:direct, :match] do
      test "同一 P1 的直接提及和订阅依次交接，先到 #{first}，撤下提及后保留阅读", f do
        assert {:ok, _} = set_direct(f.reader, Ecto.UUID.generate(), true, 0)
        registry = PostPublicationJoint.registry!()
        {fact, root} = scan_source(f)
        first = unquote(first)

        direct_before_scan(first, root.id)

        assert {:ok, _} = EventHub.handoff(registry, root.id, %{})
        assert {:ok, [%WorkItem{status: :completed}]} = scan_next(registry)
        assert [%Match{} = match] = matches(fact)
        event = Repo.get_by!(Event, type: "subs_match_created", suboperation_ref: match.match_ref)
        assert {:ok, _} = EventHub.handoff(registry, event.id, %{})

        {result, sample} =
          SqlCapture.capture("joint", "direct-match", fn -> inbox_next(registry) end)

        assert {:ok, [%WorkItem{status: :completed}]} = result
        report_inbox_sql(first, sample)
        assert {:ok, %{mention: 1, notification: 0}} = NotificationRead.summary(f.reader.id)

        direct_after_scan(first, root.id)

        assert {:ok, :mention} = deliver_direct(root.id, f.reader)
        assert {:ok, %{mention: 1, notification: 0}} = NotificationRead.summary(f.reader.id)

        assert {:ok, %{entries: [%{id: _, read_ref: _}]}} =
                 Messaging.inbox_page(f.reader.id, :mention, 10, nil)

        assert {:ok, [%{id: message, unread: true}]} =
                 Messaging.NotificationStore.page(f.reader.id, 10, "mention")

        assert {:ok, %{entries: [%{read_ref: ref}]}} =
                 with_inbox_access(registry, event, f.reader, fn access ->
                   NotificationRead.page(f.reader.id, "mention", 10, nil, fact.scope_ref, access)
                 end)

        assert {:ok, 1} =
                 with_inbox_access(
                   registry,
                   event,
                   f.reader,
                   &NotificationRead.confirm(f.reader.id, ref, &1)
                 )

        revoked = remove_direct(f, fact)
        assert {:ok, _} = EventHub.handoff(registry, revoked.id, %{})

        assert {:ok, [%WorkItem{status: :completed}]} =
                 EventHub.consume(registry, :isolated_post_direct, 0, 1)

        assert {:ok, :notification} = deliver_direct(root.id, f.reader)

        assert {:ok, [%{id: ^message, unread: false}]} =
                 Messaging.NotificationStore.page(f.reader.id, 10)

        assert {:ok, []} = Messaging.NotificationStore.page(f.reader.id, 10, "mention")
        assert {:ok, %{mention: 0, notification: 0}} = NotificationRead.summary(f.reader.id)
      end
    end

    test "直接偏好关闭再开启只撤下原 R，订阅另行暂停恢复也不补发", f do
      assert {:ok, _} = set_direct(f.reader, Ecto.UUID.generate(), true, 0)
      {registry, fact, event} = inbox_work(f)
      assert {:ok, [%WorkItem{status: :completed}]} = inbox_next(registry)
      assert {:ok, _} = set_direct(f.reader, Ecto.UUID.generate(), false, 1)
      assert {:ok, _} = set_direct(f.reader, Ecto.UUID.generate(), true, 2)
      assert {:ok, :notification} = deliver_direct(event.causation_id, f.reader)
      assert {:ok, %{notification: 1, mention: 0}} = NotificationRead.summary(f.reader.id)
      id = Ecto.UUID.generate()
      assert {:ok, %{current: paused}} = change_choice(f.community, f.reader, f.rule, :pause, id)
      assert {:ok, _} = change_choice(f.community, f.reader, paused, :resume)

      assert_recheck(
        registry,
        fact,
        f.reader,
        Repo.get_by!(CommandReceipt, command_id: id).operation_ref
      )

      assert {:ok, :withdrawn} = deliver_direct(event.causation_id, f.reader)
      assert {:ok, []} = Messaging.NotificationStore.page(f.reader.id, 10)
      assert {:ok, %{notification: 0, mention: 0}} = NotificationRead.summary(f.reader.id)
    end

    test "原订阅暂停后独立提及保留，恢复订阅不能替换原代次", f do
      assert {:ok, _} = set_direct(f.reader, Ecto.UUID.generate(), true, 0)
      {registry, fact, event} = inbox_work(f)
      assert {:ok, [%WorkItem{status: :completed}]} = inbox_next(registry)

      assert {:ok, [%{id: message}]} =
               Messaging.NotificationStore.page(f.reader.id, 10, "mention")

      assert_inbox_only(f.reader.id)

      id = Ecto.UUID.generate()
      assert {:ok, %{current: paused}} = change_choice(f.community, f.reader, f.rule, :pause, id)
      assert {:ok, _} = change_choice(f.community, f.reader, paused, :resume)

      assert_recheck(
        registry,
        fact,
        f.reader,
        Repo.get_by!(CommandReceipt, command_id: id).operation_ref
      )

      assert {:ok, :mention} = deliver_direct(event.causation_id, f.reader)
      notice_id = assert_inbox_only(f.reader.id)
      assert_mail_freeze_denied(f.reader.id, notice_id)

      assert {:ok, [%{id: ^message, unread: true}]} =
               Messaging.NotificationStore.page(f.reader.id, 10, "mention")

      assert {:ok, %{notification: 0, mention: 1}} = NotificationRead.summary(f.reader.id)
      assert {:ok, _} = set_direct(f.reader, Ecto.UUID.generate(), false, 1)
      assert {:ok, _} = set_direct(f.reader, Ecto.UUID.generate(), true, 2)
      assert {:ok, :withdrawn} = deliver_direct(event.causation_id, f.reader)
      assert {:ok, %{notification: 0, mention: 0}} = NotificationRead.summary(f.reader.id)
    end

    test "默认授权直接提及，首次显式关闭终止原依据", f do
      {_, _, event} = inbox_work(f)
      assert {:ok, :mention} = deliver_direct(event.causation_id, f.reader)
      assert {:ok, %{mention: 1}} = NotificationRead.summary(f.reader.id)
      assert {:ok, _} = set_direct(f.reader, Ecto.UUID.generate(), false, 0)
      assert {:ok, _} = set_direct(f.reader, Ecto.UUID.generate(), true, 1)
      assert {:ok, :notification} = deliver_direct(event.causation_id, f.reader)
      assert {:ok, %{mention: 0, notification: 1}} = NotificationRead.summary(f.reader.id)
    end

    test "原提及缺设置时真实 Match 延后，后来开启也不追认", f do
      {registry, _, event} = inbox_work(f)
      simulate_missing_channel(f.reader)
      assert {:ok, _} = set_direct(f.reader, Ecto.UUID.generate(), true, 0)
      assert {:error, :direct_evidence_pending} = deliver_direct(event.causation_id, f.reader)

      assert {:ok,
              [%WorkItem{status: :pending, last_error_code: "subs_match_direct_evidence_pending"}]} =
               inbox_next(registry)

      assert {:ok, []} = inbox_next(registry)
      assert {:ok, %{notification: 0, mention: 0}} = NotificationRead.summary(f.reader.id)
    end

    test "旧用户缺设置时保留原 R，之后开启不补发", f do
      command = Ecto.UUID.generate()
      assert {:ok, post} = publish(f, command)
      {fact, _, _, receipt} = evidence(f, post.id, command)
      simulate_missing_channel(f.reader)
      key = {fact.occurrence_ref, fact.scope_ref, receipt.instance_id, f.reader.id}
      assert {:ok, %{^key => :pending}} = direct([{fact, receipt}])
      assert {:ok, _} = set_direct(f.reader, Ecto.UUID.generate(), true, 0)
      assert {:ok, %{^key => :pending}} = direct([{fact, receipt}])

      assert {:ok, _} =
               Repo.transact_result(fn ->
                 CMS.Mentions.remove_source_in_transaction({:article, post.id})
               end)

      assert {:ok, %{^key => :terminated}} = direct([{fact, receipt}])
      assert {:ok, rows} = CMS.publication_mention_receipts([{fact, f.reader.id}])

      assert [%Receipt{revoked_at: %DateTime{}}] =
               rows[{fact.occurrence_ref, fact.scope_ref, f.reader.id}]
    end
  end

  defp assert_inbox_only(recipient) do
    notice_id =
      Repo.one!(
        from(n in "notice_facts",
          prefix: "messaging",
          where: n.recipient_id == ^recipient,
          select: n.id
        )
      )

    reasons =
      Repo.all(
        from(r in "notice_reasons",
          prefix: "messaging",
          where: r.notice_id == ^notice_id,
          select: {r.type, r.inbox_generation, r.email_generation}
        )
      )

    assert Enum.any?(reasons, fn {type, inbox, _} -> type == "mention" and is_integer(inbox) end)
    assert Enum.any?(reasons, fn {type, _, _} -> type == "subscription" end)
    assert Enum.all?(reasons, fn {_, _, email} -> is_nil(email) end)
    notice_id
  end

  defp assert_mail_freeze_denied(recipient, notice_id) do
    email = Repo.get!(User, recipient).email

    assert {:ok, _} =
             DeliveryRoute.register(recipient, 0, email, true, Ecto.UUID.generate())

    route = {recipient, 1, :private}
    assert {:ok, id} = DeliveryStore.plan(notice_id, "shared", 1, route, %{daily: 10})
    assert {:ok, claim} = DeliveryStore.claim([id], "worker", 10, true)
    identity = {:email, "isolated", String.replace(Ecto.UUID.generate(), "-", ""), 1}

    proof = %{
      now: 10,
      channel_enabled: true,
      routes: %{id => route},
      proofs: %{id => %{revision: 1, continuity: 1, reasons: %{mention: :eligible}}}
    }

    assert {:error, :reconcile_only} =
             DeliveryStore.freeze_verified(recipient, claim, identity, "request", fn -> proof end)

    assert {:error, :attempt_mismatch} = DeliveryStore.proof(identity)
  end

  defp remove_direct(f, fact) do
    article = Repo.get!(CMS.Model.Article, fact.target_ref)

    work =
      Repo.get_by!(CMS.Model.ArticleWorkingCopy, article_id: article.id, scope_type: :default)

    body = mock_body_bag(mock_rich_text("更新正文，移除提及"))

    assert {:ok, edited} =
             CMS.Articles.save_working_copy(
               article,
               f.community,
               work.id,
               %{body_bag: body},
               work.revision,
               f.author,
               Ecto.UUID.generate()
             )

    assert {:ok, _} =
             CMS.Articles.publish_article(
               article,
               f.community,
               %{working_copy_id: work.id, revision: edited.revision},
               fact.selection_ref,
               f.author,
               Ecto.UUID.generate()
             )

    assert {:ok, receipts} = CMS.publication_mention_receipts([{fact, f.reader.id}])

    assert [%Receipt{revoked_at: %DateTime{}, instance_id: instance}] =
             Map.fetch!(receipts, {fact.occurrence_ref, fact.scope_ref, f.reader.id})

    Repo.get_by!(Event, type: "post_direct_revoked", suboperation_ref: instance)
  end

  defp direct_before_scan(:direct, source), do: consume_direct(source)
  defp direct_before_scan(:match, _), do: :ok
  defp direct_after_scan(:match, source), do: consume_direct(source)
  defp direct_after_scan(:direct, _), do: :ok

  defp consume_direct(source) do
    registry = PostPublicationJoint.registry!()
    event = Repo.get_by!(Event, type: "post_direct_requested", causation_id: source)
    assert {:ok, _} = EventHub.handoff(registry, event.id, %{})

    assert {:ok, [%WorkItem{status: :completed}]} =
             EventHub.consume(registry, :isolated_post_direct, 0, 1)
  end

  defp deliver_direct(source, reader) do
    Repo.transact_result(fn ->
      registry = PostPublicationJoint.registry!()
      event = Repo.get_by!(Event, type: "post_direct_requested", causation_id: source)
      {:ok, original} = EventHub.source_event(registry, event.id, :post_direct_requested, 1)
      {:ok, root} = EventHub.source_event(registry, source, :post_first_visible, 1)
      assert original.payload.recipient_id == reader.id
      Subs.project_isolated_post_direct_in_transaction(root, original.payload, original.type)
    end)
  end

  defp direct(pairs) do
    Repo.transact_result(fn ->
      GroupherServer.Messaging.direct_mention_evidence_in_transaction(pairs)
    end)
  end

  defp set_direct(user, id, enabled, generation) do
    GroupherServer.Messaging.update_direct_preferences(user, id, %{
      enabled: enabled,
      generation: generation
    })
  end

  test "真实快速首发只捕获一次，P1、R、定向来源及 Match 共用原身份", f do
    command = Ecto.UUID.generate()

    {result, fresh} =
      SqlCapture.capture("first", "post_publication_joint", fn -> publish(f, command) end)

    assert {:ok, post} = result
    {fact, event, mention_edge, receipt} = evidence(f, post.id, command)
    refute Repo.get_by(CMS.Outbox.Event, event: "mention.notify", resource_id: "post:#{post.id}")
    assert fact.rule_boundary == f.rule.boundary
    assert mention_edge.occurrences_count == 2
    assert receipt.occurrence_ref == fact.occurrence_ref
    assert receipt.selection_ref == fact.selection_ref
    assert event.causation_id == nil
    assert event.suboperation_ref == Integer.to_string(fact.scope_ref)
    assert event.occurred_at == fact.occurred_at

    {replayed, replay} =
      SqlCapture.capture("replay", "post_publication_joint", fn -> publish(f, command) end)

    assert {:ok, %{id: id}} = replayed
    assert id == post.id
    assert {^fact, ^event, ^mention_edge, ^receipt} = evidence(f, id, command)

    writes = Enum.filter(fresh.queries, &(&1.verb == "INSERT"))
    domain = Enum.find_index(fresh.queries, &(&1.source == "rule_domains"))
    article = Enum.find_index(fresh.queries, &(&1.source == "articles" and &1.verb == "INSERT"))
    assert is_integer(domain) and is_integer(article) and domain < article
    assert Enum.count(writes, &String.ends_with?(&1.source || "", "mention_relations")) == 1

    refute Enum.any?(
             replay.queries,
             &(&1.verb == "INSERT" and String.ends_with?(&1.source || "", "mention_relations"))
           )

    {result, source_sql} =
      SqlCapture.capture("source", "post_publication_joint", fn ->
        PostPublicationJoint.source(event.id)
      end)

    assert {:ok, %{fact: ^fact, source_event_id: source_event_id}} = result
    assert source_event_id == event.id
    default = EventHub.registry!()
    assert {:ok, :checked} = EventHub.check_declarations!()
    assert Map.has_key?(default.listeners, :follow_notice)
    refute Map.has_key?(default.events, :post_first_visible)
    refute Map.has_key?(default.events, :post_direct_requested)
    refute Map.has_key?(default.listeners, :isolated_post_direct)
    assert {:ok, []} = EventHub.sweep(default)
    assert %Event{dispatch_status: :pending} = Repo.get!(Event, event.id)

    assert %{"listeners" => %{"subs_post_publication" => %{"isolated" => true}}} =
             event.expected_routes

    registry = PostPublicationJoint.registry!()
    assert {:ok, handoff} = EventHub.handoff(registry, event.id, %{})
    assert {:ok, ^handoff} = EventHub.handoff(registry, event.id, %{})

    assert %WorkItem{status: :pending} =
             Repo.get_by!(WorkItem, event_id: event.id, listener_key: "subs_post_publication")

    origin =
      struct!(
        Match,
        Map.merge(
          Map.take(fact, [
            :community_ref,
            :scope_ref,
            :target_ref,
            :occurrence_ref,
            :selection_ref,
            :operation_ref,
            :occurred_at,
            :rule_boundary,
            :post_generation
          ]),
          %{
            condition_id: f.rule.condition_id,
            recipient_id: f.reader.id,
            source_event_id: source_event_id,
            authorization_type: :public_post
          }
        )
      )

    match_registry = MatchRegistry.registry!()

    assert {:ok, matched} =
             Repo.transact_result(fn -> Matches.claim_in_transaction(match_registry, origin) end)

    match_event =
      Repo.get_by!(Event, type: "subs_match_created", suboperation_ref: matched.match_ref)

    assert match_event.causation_id == event.id
    assert match_event.operation_ref == fact.operation_ref
    assert match_event.occurred_at == fact.occurred_at
    assert {:ok, _} = EventHub.handoff(match_registry, match_event.id, %{})

    assert %WorkItem{status: :pending} =
             Repo.get_by!(WorkItem, event_id: match_event.id, listener_key: "isolated_subs_inbox")

    for {name, sample} <- [fresh: fresh, replay: replay, source: source_sql] do
      IO.inspect({name, SqlCapture.counts(sample.queries)["sql-count"], sample.elapsedUs},
        label: "P1 joint SQL"
      )
    end

    {:ok, destination} = scan_community(f.author)

    assert {:ok, _} =
             CMS.Articles.move(f.community, destination, id, [], f.author, Ecto.UUID.generate())

    assert %Receipt{withdrawn_at: %DateTime{}} =
             Repo.get_by!(Receipt,
               instance_id: receipt.instance_id,
               scope_type: receipt.scope_type,
               scope_ref: receipt.scope_ref
             )

    assert {:error, :post_publication_source_unverified} = PostPublicationJoint.source(event.id)
  end

  test "外层失败撤销 P1、提及和来源事件，原命令可重试", f do
    command = Ecto.UUID.generate()

    assert {:error, {:abort, id, occurrence, event_id, edge_id}} =
             Repo.transact_result(fn ->
               assert {:ok, post} = publish(f, command)
               {fact, event, mention_edge, _} = evidence(f, post.id, command)
               {:error, {:abort, post.id, fact.occurrence_ref, event.id, mention_edge.id}}
             end)

    refute Repo.get(PostPublication, occurrence)
    refute Repo.get(Event, event_id)
    refute Repo.get(Relation, edge_id)
    refute Repo.get_by(Receipt, instance_id: edge_id)
    refute Repo.get_by(CommandReceipt, command_id: command)
    assert {:ok, post} = publish(f, command)
    refute post.id == id
    assert evidence(f, post.id, command)
  end

  test "普通草稿第一次选版产生同一来源合同", f do
    assert {:ok, %{article: article, working_copy: work}} =
             CMS.Articles.create_article(f.community, :post, f.attrs, f.author,
               command_id: Ecto.UUID.generate()
             )

    assert is_nil(Repo.get_by(PostPublication, target_ref: article.id))
    command = Ecto.UUID.generate()

    assert {:ok, result} =
             CMS.Articles.publish_article(
               Repo.get!(CMS.Model.Article, article.id),
               f.community,
               %{working_copy_id: work.id, revision: work.revision},
               nil,
               f.author,
               command
             )

    {fact, event, _, receipt} = evidence(f, article.id, command)
    assert result.public.snapshot_id == fact.selection_ref
    assert receipt.occurrence_ref == fact.occurrence_ref
    assert {:ok, %{fact: ^fact}} = PostPublicationJoint.source(event.id)
  end

  test "解除审核才登记原选版的 P1、真实提及与来源；回滚和恢复不重复登记", f do
    require_review(f.community)
    command = Ecto.UUID.generate()

    {published, held_sql} =
      SqlCapture.capture("review_held", "post_publication_joint", fn ->
        CMS.Articles.create_and_publish_article(f.community, :post, f.attrs, f.author,
          command_id: command
        )
      end)

    assert {:ok, %{article: article, public: public}} = published

    operation = Repo.get_by!(CommandReceipt, command_id: command).operation_ref
    assert public.snapshot_id

    hold =
      Repo.get_by!(CMS.Model.ArticleReviewBlock,
        article_id: article.id,
        community_id: f.community.id,
        type: :ai_review_hold
      )

    pending = Repo.get!(CMS.Articles.PostPublications.Pending, article.id)
    binding = Repo.get!(CMS.Model.BindingInstance, pending.scope_ref)
    assert binding.community_id == f.community.id

    mention_edge =
      Repo.get_by!(Relation, source_article_id: article.id, target_user_id: f.reader.id)

    assert mention_edge.occurrences_count == 2
    refute Repo.get_by(Receipt, instance_id: mention_edge.id)
    refute Repo.get_by(PostPublication, target_ref: article.id)
    refute Repo.get_by(Event, type: "post_first_visible", operation_ref: operation)

    {late_reader, late_rule} = choose_reader(f)
    assert late_rule.boundary > f.rule.boundary

    request_id = hold.artiment_review_id

    assert {:ok, _} =
             Repo.transact_result(fn -> CMS.Review.Requests.claim_in_transaction(request_id) end)

    release = fn -> CMS.Review.apply_result_internal(request_id, %{"status" => "clear"}) end

    assert {:error, :abort_release} =
             Repo.transact_result(fn ->
               assert {:ok, %{applied_at: %DateTime{}}} = release.()
               assert Repo.get_by!(PostPublication, target_ref: article.id)
               assert Repo.get_by!(Event, type: "post_first_visible", operation_ref: request_id)
               assert Repo.get_by!(Receipt, instance_id: mention_edge.id)
               {:error, :abort_release}
             end)

    assert Repo.reload!(hold).resolved_at == nil
    assert Repo.reload!(pending) == pending
    refute Repo.get_by(PostPublication, target_ref: article.id)
    refute Repo.get_by(Event, type: "post_first_visible", operation_ref: request_id)
    refute Repo.get_by(Receipt, instance_id: mention_edge.id)

    {result, sql} = SqlCapture.capture("review_release", "post_publication_joint", release)
    assert {:ok, %{applied_at: %DateTime{}}} = result
    fact = Repo.get_by!(PostPublication, target_ref: article.id)
    event = Repo.get_by!(Event, type: "post_first_visible", operation_ref: request_id)
    receipt = Repo.get_by!(Receipt, instance_id: mention_edge.id)
    assert fact.selection_ref == public.snapshot_id
    assert fact.selection_operation_ref == operation
    assert fact.scope_ref == pending.scope_ref
    assert fact.physical_binding_id == binding.physical_binding_id
    assert fact.rule_boundary == late_rule.boundary
    assert receipt.occurrence_ref == fact.occurrence_ref
    assert receipt.selection_ref == fact.selection_ref
    assert receipt.recipient_id == f.reader.id

    assert {:ok, %{fact: ^fact, source_event_id: source_id}} =
             PostPublicationJoint.source(event.id)

    assert source_id == event.id
    refute Repo.get(CMS.Articles.PostPublications.Pending, article.id)
    {stale, replay_sql} = SqlCapture.capture("review_replay", "post_publication_joint", release)
    assert {:ok, :stale} = stale

    review_events =
      Repo.all(
        from(e in Event, where: e.operation_ref == ^request_id, select: {e.type, e.business_key})
      )

    assert Enum.sort(review_events) == [
             {"post_comment_review_page",
              Jason.encode!([article.id, article.id, request_id, "first"])},
             {"post_first_visible", Jason.encode!([fact.occurrence_ref])}
           ]

    for {table, count} <- [
          {"post_publications", 1},
          {"event_hub_events", 2},
          {"mention_receipts", 1}
        ] do
      insert? = &(&1.source == table and &1.verb == "INSERT")
      assert Enum.count(sql.queries, insert?) == count
      refute Enum.any?(held_sql.queries, insert?)
      refute Enum.any?(replay_sql.queries, insert?)
    end

    for {name, sample} <- [held: held_sql, release: sql, review_replay: replay_sql] do
      IO.inspect(
        {name, SqlCapture.counts(sample.queries)["sql-count"], sample.elapsedUs,
         Enum.sum(Enum.map(sample.queries, & &1.queryUs))},
        label: "P1 review SQL"
      )
    end

    registry = PostPublicationJoint.registry!()
    assert {:ok, _} = EventHub.handoff(registry, event.id, %{})
    work = Repo.get_by!(WorkItem, event_id: event.id, listener_key: "subs_post_publication")
    assert {:ok, claim} = WorkItems.claim(work.id)
    assert {:ok, [_]} = Runner.run(registry, :subs_post_publication, [claim])
    assert [_, _] = original_matches = matches(fact)

    assert MapSet.new(original_matches, &{&1.condition_id, &1.recipient_id}) ==
             MapSet.new([
               {f.rule.condition_id, f.reader.id},
               {late_rule.condition_id, late_reader.id}
             ])

    for match <- original_matches do
      assert match.source_event_id == event.id
      assert match.selection_ref == fact.selection_ref
    end

    {:ok, reviewer} = scan_user()

    %CMS.Model.CommunityAdmin{}
    |> CMS.Model.CommunityAdmin.changeset(%{
      user_id: reviewer.id,
      community_id: f.community.id,
      permissions: %{"review.decide" => true}
    })
    |> Repo.insert!()

    for action <- [:reject, :approve] do
      assert {:ok, _} =
               CMS.decide_review_target(
                 "article:#{article.id}",
                 "community:#{f.community.id}",
                 action,
                 reviewer,
                 Ecto.UUID.generate()
               )

      if action == :reject do
        assert {:error, :post_publication_source_unverified} =
                 PostPublicationJoint.source(event.id)
      end
    end

    assert {:ok, %{fact: ^fact}} = PostPublicationJoint.source(event.id)
    assert Repo.get_by!(PostPublication, target_ref: article.id) == fact
    assert Repo.get_by!(Receipt, instance_id: mention_edge.id) == receipt
    assert matches(fact) == original_matches

    assert [^source_id] =
             Repo.all(
               from(e in Event,
                 where: e.type == "post_first_visible" and e.payload["target_ref"] == ^article.id,
                 select: e.id
               )
             )
  end

  test "审核中镜像和草稿编辑不替换原连续范围及选版", f do
    require_review(f.community)

    assert {:ok, %{article: post}} =
             CMS.Articles.create_and_publish_article(f.community, :post, f.attrs, f.author,
               command_id: Ecto.UUID.generate()
             )

    article = Repo.get!(CMS.Model.Article, post.id)
    public = Repo.get!(CMS.Model.ArticlePublic, post.id)
    pending = Repo.get!(CMS.Articles.PostPublications.Pending, post.id)
    destination = community_without_domain(f.author)

    assert {:ok, _} =
             CMS.Articles.mirror(
               destination,
               post.id,
               [],
               f.author,
               f.community,
               Ecto.UUID.generate()
             )

    work = Repo.get_by!(CMS.Model.ArticleWorkingCopy, article_id: post.id, scope_type: :default)

    assert {:ok, _} =
             CMS.Articles.save_working_copy(
               article,
               f.community,
               work.id,
               %{title: "Draft edited during review"},
               work.revision,
               f.author,
               Ecto.UUID.generate()
             )

    assert Repo.get!(CMS.Model.ArticlePublic, post.id).snapshot_id == public.snapshot_id
    assert {:ok, _} = clear_initial_review(f.community, post.id)
    fact = Repo.get_by!(PostPublication, target_ref: post.id)
    assert fact.scope_ref == pending.scope_ref
    assert fact.community_id == f.community.id
    assert fact.selection_ref == public.snapshot_id
    assert fact.rule_boundary == f.rule.boundary
  end

  test "审核中进入回收站不发布，永久删除清理原凭据", f do
    require_review(f.community)

    assert {:ok, %{article: post}} =
             CMS.Articles.create_and_publish_article(f.community, :post, f.attrs, f.author,
               command_id: Ecto.UUID.generate()
             )

    article = Repo.get!(CMS.Model.Article, post.id)
    pending = Repo.get!(CMS.Articles.PostPublications.Pending, post.id)
    assert {:ok, item} = CMS.Articles.trash(article, f.author, community: f.community)
    assert Repo.reload!(pending) == pending
    refute Repo.get_by(PostPublication, target_ref: post.id)

    assert {:ok, %{done: true}} = CMS.Articles.permanently_delete_trashed(item.hash_id, f.author)
    refute Repo.get(CMS.Model.Article, post.id)
    refute Repo.get(CMS.Articles.PostPublications.Pending, post.id)
    refute Repo.get_by(PostPublication, target_ref: post.id)
  end

  test "审核中 A → B → A 不恢复原首发资格，回滚及重放不改变选版历史", f do
    require_review(f.community)

    assert {:ok, %{article: article, public: original}} =
             CMS.Articles.create_and_publish_article(f.community, :post, f.attrs, f.author,
               command_id: Ecto.UUID.generate()
             )

    work =
      Repo.get_by!(CMS.Model.ArticleWorkingCopy, article_id: article.id, scope_type: :default)

    assert {:ok, saved} =
             CMS.Articles.save_working_copy(
               article,
               f.community,
               work.id,
               %{title: "New selection during review"},
               work.revision,
               f.author,
               Ecto.UUID.generate()
             )

    command_b = Ecto.UUID.generate()
    command_a = Ecto.UUID.generate()

    reselect = fn source, previous, command ->
      CMS.Gate.RateLimit.Publish.mock_publish_throttle_attr(
        :last_publish_time,
        f.author,
        minutes: -CMS.Gate.RateLimit.Publish.Config.publish_throttle().interval_minutes
      )

      CMS.Articles.publish_article(article, f.community, source, previous, f.author, command)
    end

    b = %{working_copy_id: saved.id, revision: saved.revision}

    assert {:error, :abort_selection} =
             Repo.transact_result(fn ->
               assert {:ok, _} = reselect.(b, original.snapshot_id, command_b)
               {:error, :abort_selection}
             end)

    assert Repo.get!(CMS.Model.ArticlePublic, article.id).snapshot_id == original.snapshot_id
    refute Repo.get_by(CommandReceipt, command_id: command_b)

    assert {:ok, %{public: replacement}} = reselect.(b, original.snapshot_id, command_b)

    refute replacement.snapshot_id == original.snapshot_id
    assert {:ok, %{snapshot: %{id: snapshot_b}}} = reselect.(b, original.snapshot_id, command_b)
    assert snapshot_b == replacement.snapshot_id
    a = %{snapshot_id: original.snapshot_id}
    assert {:ok, %{public: returned}} = reselect.(a, snapshot_b, command_a)
    assert returned.snapshot_id == original.snapshot_id

    assert {:ok, _} = clear_initial_review(f.community, article.id)
    refute Repo.get(CMS.Articles.PostPublications.Pending, article.id)
    refute Repo.get_by(PostPublication, target_ref: article.id)
    assert {:ok, %{snapshot: %{id: snapshot_a}}} = reselect.(a, snapshot_b, command_a)
    assert snapshot_a == original.snapshot_id
    refute Repo.get_by(PostPublication, target_ref: article.id)
    refute Repo.get_by(Receipt, source_ref: article.id)
    refute Repo.get_by(Match, target_ref: article.id)

    refute Repo.exists?(
             from(e in Event,
               where: e.type == "post_first_visible" and e.payload["target_ref"] == ^article.id
             )
           )
  end

  defp require_review(community) do
    assert {:ok, %{community: config}} = ReviewBot.configs_for_target(community.id, :article)

    config
    |> ReviewBotConfig.changeset(%{review_mode: :ai_first, version: config.version + 1})
    |> Repo.update!()
  end

  defp clear_initial_review(community, article_id) do
    hold =
      Repo.one!(
        from(block in CMS.Model.ArticleReviewBlock,
          where:
            block.article_id == ^article_id and block.community_id == ^community.id and
              block.type == :ai_review_hold and is_nil(block.resolved_at),
          order_by: [desc: block.id],
          limit: 1
        )
      )

    assert {:ok, _} =
             Repo.transact_result(fn ->
               CMS.Review.Requests.claim_in_transaction(hold.artiment_review_id)
             end)

    CMS.Review.apply_result_internal(hold.artiment_review_id, %{"status" => "clear"})
  end

  test "三页首发扫描可接管失联领取，原条件去重，暂停恢复和重订不会追认", f do
    readers = for _ <- 1..12, do: choose_reader(f)
    {paused_reader, paused_rule} = Enum.at(readers, 4)
    {cancelled_reader, cancelled_rule} = Enum.at(readers, 8)
    {fact, root} = scan_source(f)
    registry = PostPublicationJoint.registry!()

    # 07 的独立逐条交接若已写过同一条件，扫描读回首份原身份。
    origin =
      struct!(
        Match,
        Map.merge(
          Map.take(fact, Match.__schema__(:fields)),
          %{
            condition_id: f.rule.condition_id,
            recipient_id: f.reader.id,
            source_event_id: root.id,
            authorization_type: :public_post
          }
        )
      )

    assert {:ok, prior} =
             Repo.transact_result(fn -> Matches.claim_in_transaction(registry, origin) end)

    assert {:ok, handoff} = EventHub.handoff(registry, root.id, %{})
    assert {:ok, ^handoff} = EventHub.handoff(registry, root.id, %{})
    assert {:ok, [lost]} = WorkItems.claim_batch("subs_post_publication", 0, 1)

    Repo.update!(
      Ecto.Changeset.change(lost, lease_until: DateTime.add(DateTime.utc_now(:second), -1))
    )

    {result, sql} =
      SqlCapture.capture("recover", "subs_post_scan", fn -> scan_next(registry) end)

    assert {:ok, [%WorkItem{status: :completed, claim_generation: generation}]} = result
    assert generation == lost.claim_generation + 1
    assert {:error, :stale_claim} = Runner.run(registry, :subs_post_publication, [lost])
    assert length(matches(fact)) == 4
    assert Repo.get!(Match, prior.match_ref) == prior
    assert Enum.count(sql.queries, &(&1.source == "conditions" and &1.verb == "SELECT")) == 1
    refute Enum.any?(sql.queries, &(&1.source == "users"))

    if System.get_env("SUBS_MATCH_SQL") == "1" do
      IO.inspect(
        {SqlCapture.counts(sql.queries), sql.elapsedUs,
         Enum.map(sql.queries, &{&1.verb, &1.source})},
        label: "Subs recovered first page SQL"
      )
    end

    assert {:ok, %{current: paused}} =
             change_choice(f.community, paused_reader, paused_rule, :pause)

    assert {:ok, _} = change_choice(f.community, paused_reader, paused, :resume)
    assert {:ok, _} = change_choice(f.community, cancelled_reader, cancelled_rule, :cancel)
    choose_reader(f, cancelled_reader)
    {late_reader, _} = choose_reader(f)

    # 页事务提交后没有手动唤醒或交接；补扫从持久游标恢复。
    page = sweep_scan_page(registry, root)
    assert {:ok, [%WorkItem{status: :completed}]} = scan_next(registry)
    assert length(matches(fact)) == 8
    sweep_scan_page(registry, page)
    assert {:ok, [%WorkItem{status: :completed}]} = scan_next(registry)
    assert {:ok, _} = EventHub.sweep(registry)
    assert {:ok, []} = scan_next(registry)

    found = matches(fact)
    excluded = [paused_reader.id, cancelled_reader.id, late_reader.id]
    assert length(found) == 11
    refute Enum.any?(found, &(&1.recipient_id in excluded))

    assert Enum.all?(
             found,
             &(&1.source_event_id == root.id and &1.selection_ref == fact.selection_ref)
           )

    assert length(Enum.uniq_by(found, & &1.condition_id)) == 11

    assert Repo.aggregate(
             from(e in Event,
               where: e.type == "subs_match_created" and e.causation_id == ^root.id
             ),
             :count
           ) == 11

    registry = EventHub.registry!()
    refute Map.has_key?(registry.events, :subs_match_created)
    refute Map.has_key?(registry.listeners, :isolated_subs_match)
  end

  test "后续页不会在原连续绑定被撤销后使用新社区的公开权限", f do
    for _ <- 1..5, do: choose_reader(f)
    {fact, root} = scan_source(f)
    registry = PostPublicationJoint.registry!()

    assert {:ok, _} = EventHub.handoff(registry, root.id, %{})
    assert {:ok, [%WorkItem{status: :completed}]} = scan_next(registry)
    first = matches(fact)
    assert length(first) == 4

    {:ok, another} = scan_community(f.author)

    assert {:ok, _} =
             CMS.Articles.move(
               f.community,
               another,
               fact.target_ref,
               [],
               f.author,
               Ecto.UUID.generate()
             )

    sweep_scan_page(registry, root)
    assert {:ok, [%WorkItem{status: :completed}]} = scan_next(registry)
    assert matches(fact) == first
  end

  test "作者自订阅首发直接终结，同次其他订阅与提及独立处理", f do
    {author, rule} = choose_reader(f, f.author)
    {other, _} = choose_reader(f)
    registry = PostPublicationJoint.registry!()
    {fact, root} = scan_source(f)
    simulate_missing_channel(f.reader)
    assert {:ok, _} = EventHub.handoff(registry, root.id, %{})
    assert {:ok, [%WorkItem{status: :completed}]} = scan_next(registry)
    by_recipient = Map.new(matches(fact), &{&1.recipient_id, &1})
    assert map_size(by_recipient) == 3

    deliver = fn recipient ->
      match = Map.fetch!(by_recipient, recipient.id)
      event = Repo.get_by!(Event, type: "subs_match_created", suboperation_ref: match.match_ref)
      assert {:ok, handoff} = EventHub.handoff(registry, event.id, %{})
      assert {:ok, [%WorkItem{event_id: id} = work]} = inbox_next(registry)
      assert id == event.id
      assert {:ok, ^handoff} = EventHub.handoff(registry, event.id, %{})
      work
    end

    {self_work, sample} = SqlCapture.capture("delivery", "self", fn -> deliver.(author) end)
    assert %WorkItem{status: :completed, last_error_code: nil} = self_work
    refute Enum.any?(sample.queries, &(&1.source in ["notice_facts", "notice_reasons"]))
    report_inbox_sql(:self, sample)
    assert %WorkItem{status: :completed} = deliver.(other)

    assert %WorkItem{status: :pending, last_error_code: "subs_match_direct_evidence_pending"} =
             deliver.(f.reader)

    assert {:ok, %{notification: 1}} = NotificationRead.summary(other.id)

    command = Ecto.UUID.generate()
    assert {:ok, _} = change_choice(f.community, author, rule, :pause, command)
    operation = Repo.get_by!(CommandReceipt, command_id: command).operation_ref
    scope = Repo.get_by!(Event, type: "subs_match_recheck_scope", operation_ref: operation)
    consume_recheck(registry, scope)
    assert [recheck] = recheck_children(scope)
    consume_recheck(registry, recheck)

    assert {:ok, %{notification: 0}} = NotificationRead.summary(author.id)

    refute Repo.exists?(
             from(n in "notice_facts",
               where: n.recipient_id == ^author.id and n.occurrence_ref == ^fact.occurrence_ref
             ),
             prefix: "messaging"
           )
  end

  test "真实订阅 Match 只投影一行，重复交接不重复增加未读", f do
    reader = subscription_only_reader(f)
    {registry, fact, event} = inbox_work(f)
    assert {:ok, handoff} = EventHub.handoff(registry, event.id, %{})

    {result, sample} =
      SqlCapture.capture("delivery", "subs_match_inbox", fn -> inbox_next(registry) end)

    assert {:ok, [%WorkItem{status: :completed}]} = result
    assert {:ok, ^handoff} = EventHub.handoff(registry, event.id, %{})
    assert {:ok, []} = inbox_next(registry)
    assert [%Match{match_ref: ref, channel_generation: generation}] = matches(fact)
    assert ref == event.payload["match_ref"]

    assert [{^ref, ^generation, nil, %DateTime{}}] =
             Repo.all(
               from(n in "notice_facts",
                 join: r in "notice_reasons",
                 on: r.notice_id == n.id,
                 where: n.recipient_id == ^reader.id and n.occurrence_ref == ^fact.occurrence_ref,
                 select: {r.instance_ref, r.inbox_generation, r.email_generation, r.confirmed_at}
               ),
               prefix: "messaging"
             )

    assert [domain_lock, rule_check] = Enum.filter(sample.queries, &(&1.source == "rule_domains"))
    assert [article_lock] = Enum.filter(sample.queries, &(&1.source == "articles"))
    assert domain_lock.sequence < article_lock.sequence
    assert article_lock.sequence < rule_check.sequence
    report_inbox_sql(:delivery, sample)

    assert {:ok, %{notification: 1, mention: 0}} =
             with_inbox_access(
               registry,
               event,
               reader,
               &NotificationRead.checked_summary(reader.id, 10, &1)
             )

    assert {:ok, %{entries: [%{shape: "single", unread: true, read_ref: reference}]}} =
             with_inbox_access(registry, event, reader, fn access ->
               NotificationRead.page(reader.id, "notification", 10, nil, fact.scope_ref, access)
             end)

    assert {:ok, _} =
             with_inbox_access(
               registry,
               event,
               reader,
               &NotificationRead.confirm(reader.id, reference, &1)
             )

    assert {:ok, %{notification: 0, mention: 0}} =
             with_inbox_access(
               registry,
               event,
               reader,
               &NotificationRead.checked_summary(reader.id, 10, &1)
             )
  end

  test "已投影但原范围撤权时拒绝旧阅读引用并隐藏未读", f do
    reader = subscription_only_reader(f)
    {registry, fact, event} = inbox_work(f)
    assert {:ok, [%WorkItem{status: :completed}]} = inbox_next(registry)

    assert {:ok, %{entries: [%{read_ref: reference}]}} =
             with_inbox_access(registry, event, reader, fn access ->
               NotificationRead.page(reader.id, "notification", 10, nil, fact.scope_ref, access)
             end)

    assert {:ok, _} = move(f, community_without_domain(f.author), fact)

    assert {:ok, %{notification: 0, mention: 0}} =
             with_inbox_access(
               registry,
               event,
               reader,
               &NotificationRead.checked_summary(reader.id, 10, &1)
             )

    assert {:error, :unavailable} =
             with_inbox_access(
               registry,
               event,
               reader,
               &NotificationRead.confirm(reader.id, reference, &1)
             )
  end

  test "模块关闭只登记原代次，三页撤权与续页同进退，重开不扫描新资格", f do
    registry = PostPublicationJoint.registry!()
    for _ <- 1..8, do: choose_reader(f)
    old = scan_nine(f, registry)
    operation = Ecto.UUID.generate()

    {result, write} =
      SqlCapture.capture("recheck", "scope", fn ->
        CMS.Dashboard.update_for_operations(f.community, :enable, %{post: false}, operation)
      end)

    assert {:ok, _} = result
    refute Enum.any?(write.queries, &(&1.source == "matches"))
    root = Repo.get_by!(Event, type: "subs_match_recheck_scope", operation_ref: operation)
    assert root.payload["generation"] == hd(old).post_generation

    assert {:ok, _} =
             CMS.Dashboard.update_for_operations(
               f.community,
               :enable,
               %{post: true},
               Ecto.UUID.generate()
             )

    fresh = scan_nine(f, registry)
    refute hd(fresh).post_generation == hd(old).post_generation

    assert {:ok, runtime} = EventHub.source_event(registry, root.id, :subs_match_recheck_scope, 1)

    assert {:error, :forced} =
             Repo.transact_result(fn ->
               assert {:ok, :completed} = Subs.MatchRechecks.handle(runtime, %{})
               assert length(recheck_children(root)) == 5
               {:error, :forced}
             end)

    assert recheck_children(root) == []
    report_inbox_sql(:recheck_scope, write)
    refs = Enum.sort(Enum.map(old, & &1.match_ref))

    Enum.reduce([4, 4, 1], {root, refs}, fn size, {page, pending} ->
      {_, sample} =
        SqlCapture.capture("recheck", "page", fn -> consume_recheck(registry, page) end)

      assert Enum.count(sample.queries, &(&1.source == "matches" and &1.verb == "SELECT")) == 1
      report_inbox_sql(:recheck_page, sample)
      children = recheck_children(page)
      {items, next} = Enum.split_with(children, &(&1.type == "subs_match_recheck"))
      {expected, remaining} = Enum.split(pending, size)
      assert Enum.sort(Enum.map(items, & &1.suboperation_ref)) == expected
      assert Enum.all?(items, &(&1.payload["source_event_id"] == hd(old).source_event_id))

      case remaining do
        [] ->
          assert next == []

        _ ->
          assert [continuation] = next
          assert continuation.type == "subs_match_recheck_page"
          assert continuation.payload["after_match_ref"] == List.last(expected)
          assert continuation.payload["scope_event_id"] == root.id
          {continuation, remaining}
      end
    end)

    before_replay = recheck_children(root)

    assert {:ok, :completed} =
             Repo.transact_result(fn -> Subs.MatchRechecks.handle(runtime, %{}) end)

    assert Enum.sort(recheck_children(root)) == Enum.sort(before_replay)
  end

  test "恢复登记失败回滚，原回执与扫描队列都不留存", f do
    {fact, root} = scan_source(f)
    article = Repo.get!(CMS.Model.Article, fact.target_ref)
    assert {:ok, item} = CMS.Articles.trash(article, f.author, community: f.community)
    command = Ecto.UUID.generate()

    assert {:error, {:forced, event_id}} =
             Repo.transact_result(fn ->
               assert {:ok, _} =
                        CMS.Articles.restore_trashed_receipt(item.hash_id, f.author,
                          command_id: command,
                          community_id: f.community.id,
                          thread: :post
                        )

               receipt = Repo.get_by!(CommandReceipt, command_id: command)
               lifecycle = Repo.get_by!(CMS.Model.ArticleLifecycle, article_id: item.article_id)
               assert {:ok, event} = PostRecovery.register(root, receipt, lifecycle.version)
               {:error, {:forced, event.id}}
             end)

    refute Repo.get_by(CommandReceipt, command_id: command)
    refute Repo.get(Event, event_id)
    assert Repo.get_by!(CMS.Model.TrashedArticle, hash_id: item.hash_id)
    assert {:ok, proofs} = CMS.Articles.PostPublications.verify([fact.occurrence_ref])
    assert %{status: :unavailable} = Map.fetch!(proofs, fact.occurrence_ref)
  end

  test "恢复后迁出原绑定，生命周期版本相同也终结原扫描", f do
    {fact, root} = scan_source(f)
    article = Repo.get!(CMS.Model.Article, fact.target_ref)
    assert {:ok, item} = CMS.Articles.trash(article, f.author, community: f.community)
    recovered = restore_with_scan(f, item, root)
    assert {:ok, _} = move(f, community_without_domain(f.author), fact)
    lifecycle = Repo.get_by!(CMS.Model.ArticleLifecycle, article_id: fact.target_ref)
    assert lifecycle.version == recovered.payload.lifecycle_version

    assert {:ok, proofs} = CMS.Articles.PostPublications.verify([fact.occurrence_ref])
    assert proofs[fact.occurrence_ref].status == :terminated

    assert {:ok, _} = EventHub.handoff(PostRecovery.registry!(), recovered.id, %{})
    assert {:ok, [%WorkItem{status: :completed}]} = run_recovery(recovered)
    assert matches(fact) == []
    refute Repo.get_by(Event, type: "isolated_post_recovered", causation_id: recovered.id)
  end

  test "末页完成后按恢复回执新扫描，旧恢复迟到不展开，隐藏期间新订阅不补收", f do
    registry = PostPublicationJoint.registry!()
    for _ <- 1..8, do: choose_reader(f)
    {fact, root} = scan_source(f)

    page =
      Enum.reduce(1..3, root, fn _, source ->
        assert {:ok, _} = EventHub.handoff(registry, source.id, %{})
        work = scan_work(source)
        assert {:ok, claim} = WorkItems.claim(work.id)

        assert {:ok, [%WorkItem{status: :completed}]} =
                 Runner.run(registry, :subs_post_publication, [claim])

        Repo.get_by(Event, type: "subs_post_scan_page", causation_id: source.id)
      end)

    assert is_nil(page)
    originals = matches(fact)
    assert length(originals) == 9

    article = Repo.get!(CMS.Model.Article, fact.target_ref)
    assert {:ok, item} = CMS.Articles.trash(article, f.author, community: f.community)
    {late, _} = choose_reader(f)
    first = restore_with_scan(f, item, root)
    assert {:ok, item} = CMS.Articles.trash(article, f.author, community: f.community)
    assert {:ok, _} = EventHub.handoff(PostRecovery.registry!(), first.id, %{})
    assert {:ok, [%WorkItem{status: :completed}]} = run_recovery(first)
    refute Repo.get_by(Event, type: "isolated_post_recovered", causation_id: first.id)

    second = restore_with_scan(f, item, root)
    refute first.id == second.id
    assert {:ok, _} = EventHub.handoff(PostRecovery.registry!(), second.id, %{})
    assert_replayed_handoff(PostRecovery.registry!(), second.id, %{})

    last =
      Enum.reduce(1..3, second, fn _, source ->
        assert {:ok, _} = EventHub.handoff(PostRecovery.registry!(), source.id, %{})
        assert {:ok, [%WorkItem{status: :completed}]} = run_recovery(source)
        assert_replayed_handoff(PostRecovery.registry!(), source.id, %{})
        Repo.get_by(Event, type: "isolated_post_recovered", causation_id: source.id)
      end)

    assert is_nil(last)
    assert matches(fact) == originals
    refute Enum.any?(originals, &(&1.recipient_id == late.id))

    assert Repo.aggregate(
             from(e in Event,
               where: e.type == "subs_match_created" and e.causation_id == ^root.id
             ),
             :count
           ) == 9
  end

  test "恢复与原工作反序消费，连续资格只确认一次", f do
    for order <- [:recovery_first, :delivery_first] do
      {reader, _} = choose_reader(f)
      registry = PostPublicationJoint.registry!()
      {fact, root} = scan_source(f)
      assert {:ok, _} = EventHub.handoff(registry, root.id, %{})
      work = scan_work(root)
      assert {:ok, claim} = WorkItems.claim(work.id)

      assert {:ok, [%WorkItem{status: :completed}]} =
               Runner.run(registry, :subs_post_publication, [claim])

      match = Enum.find(matches(fact), &(&1.recipient_id == reader.id))
      event = Repo.get_by!(Event, type: "subs_match_created", suboperation_ref: match.match_ref)
      assert {:ok, _} = EventHub.handoff(registry, event.id, %{})
      work = Repo.get_by!(WorkItem, event_id: event.id, listener_key: "isolated_subs_inbox")
      article = Repo.get!(CMS.Model.Article, fact.target_ref)
      assert {:ok, item} = CMS.Articles.trash(article, f.author, community: f.community)
      assert {:ok, claim} = WorkItems.claim(work.id)

      assert {:ok, [%WorkItem{status: :pending} = pending]} =
               Runner.run(registry, :isolated_subs_inbox, [claim])

      assert {:ok, %{notification: 0}} = NotificationRead.summary(reader.id)
      recovered = restore_with_scan(f, item, root)
      assert {:ok, _} = EventHub.handoff(PostRecovery.registry!(), recovered.id, %{})

      run = fn
        :recovery ->
          assert {:ok, [%WorkItem{status: :completed}]} = run_recovery(recovered)

        :delivery ->
          Repo.update!(
            Ecto.Changeset.change(pending,
              available_at: DateTime.add(DateTime.utc_now(:second), -1)
            )
          )

          assert {:ok, claim} = WorkItems.claim(work.id)

          assert {:ok, [%WorkItem{status: :completed}]} =
                   Runner.run(registry, :isolated_subs_inbox, [claim])
      end

      Enum.each(
        if(order == :recovery_first, do: [:recovery, :delivery], else: [:delivery, :recovery]),
        run
      )

      assert_replayed_handoff(PostRecovery.registry!(), recovered.id, %{})
      assert_replayed_handoff(registry, event.id, %{})
      assert {:error, :not_claimable} = WorkItems.claim(work.id)
      assert {:ok, %{notification: 1}} = NotificationRead.summary(reader.id)
      assert Repo.get!(Match, match.match_ref) == match

      assert Repo.aggregate(
               from(e in Event,
                 where: e.type == "subs_match_created" and e.suboperation_ref == ^match.match_ref
               ),
               :count
             ) == 1
    end
  end

  test "停止首发后，独立扫描积压从原事件继续至末页", f do
    registry = PostPublicationJoint.registry!()
    for _ <- 1..8, do: choose_reader(f)
    {fact, root} = scan_source(f)
    assert {:ok, _} = EventHub.handoff(registry, root.id, %{})
    assert_replayed_handoff(registry, root.id, %{})
    assert matches(fact) == []
    first = scan_work(root)
    assert first.status == :pending
    assert first.attempts == 0
    assert Repo.get!(Event, root.id).dispatch_status == :dispatched

    assert Repo.aggregate(
             from(w in WorkItem, where: w.event_id == ^root.id and w.status == :pending),
             :count
           ) == 1

    age = DateTime.diff(DateTime.utc_now(:second), first.inserted_at)
    assert age >= 0

    # 只恢复本次首发的工作，不抢占其他实例的扫描。
    started = System.monotonic_time()

    final =
      Enum.reduce([4, 8, 9], root, fn expected, page ->
        work = scan_work(page)
        assert {:ok, claimed} = WorkItems.claim(work.id)

        assert {:ok, [%WorkItem{status: :completed}]} =
                 Runner.run(registry, :subs_post_publication, [claimed])

        assert length(matches(fact)) == expected
        assert {:error, :not_claimable} = WorkItems.claim(work.id)
        assert_replayed_handoff(registry, page.id, %{})
        next = Repo.get_by(Event, type: "subs_post_scan_page", causation_id: page.id)

        if next do
          assert {:ok, _} = EventHub.handoff(registry, next.id, %{})
        end

        next
      end)

    assert is_nil(final)
    assert Enum.all?(matches(fact), &(&1.source_event_id == root.id))

    source_ids =
      Repo.all(
        from(e in Event,
          where:
            e.id == ^root.id or
              (e.type == "subs_post_scan_page" and e.payload["source_event_id"] == ^root.id),
          select: e.id
        )
      )

    assert length(source_ids) == 3

    refute Repo.exists?(
             from(w in WorkItem, where: w.event_id in ^source_ids and w.status != :completed)
           )

    assert Repo.aggregate(
             from(e in Event,
               where: e.type == "subs_match_created" and e.causation_id == ^root.id
             ),
             :count
           ) == 9

    elapsed = System.convert_time_unit(System.monotonic_time() - started, :native, :microsecond)
    IO.inspect({1, age, elapsed}, label: "Subs scan backlog, oldest seconds, drain us")
  end

  test "真实回收和恢复期间拒绝旧阅读引用，恢复后只读回已确认历史", f do
    reader = subscription_only_reader(f)
    {registry, fact, event} = inbox_work(f)
    work = Repo.get_by!(WorkItem, event_id: event.id, listener_key: "isolated_subs_inbox")
    assert {:ok, claimed} = WorkItems.claim(work.id)

    assert {:ok, [%WorkItem{status: :completed}]} =
             Runner.run(registry, :isolated_subs_inbox, [claimed])

    page = fn access ->
      NotificationRead.page(reader.id, "notification", 10, nil, fact.scope_ref, access)
    end

    assert {:ok, %{entries: [%{read_ref: ref}]}} =
             with_inbox_access(registry, event, reader, page)

    confirm = fn access -> NotificationRead.confirm(reader.id, ref, access) end
    assert {:ok, 1} = with_inbox_access(registry, event, reader, confirm)
    article = Repo.get!(CMS.Model.Article, fact.target_ref)
    assert {:ok, item} = CMS.Articles.trash(article, f.author, community: f.community)
    assert {:error, :unavailable} = with_inbox_access(registry, event, reader, page)
    assert {:error, :unavailable} = with_inbox_access(registry, event, reader, confirm)
    {late, _} = choose_reader(f)
    id = Ecto.UUID.generate()

    for _ <- 1..2 do
      assert {:ok, _} =
               CMS.Articles.restore_trashed_receipt(item.hash_id, f.author,
                 command_id: id,
                 community_id: f.community.id,
                 thread: :post
               )
    end

    assert {:ok, %{entries: [%{unread: false}]}} =
             with_inbox_access(registry, event, reader, page)

    assert {:ok, %{notification: 0}} = NotificationRead.summary(reader.id)
    assert {:ok, %{notification: 0}} = NotificationRead.summary(late.id)
    assert [%Match{recipient_id: recipient}] = matches(fact)
    assert recipient == reader.id
    assert Repo.reload!(fact) == fact
    assert_replayed_handoff(registry, event.id, %{})
  end

  test "未确认 Match 隐藏后原关系暂停恢复，迟到工作不补发", f do
    reader = subscription_only_reader(f)
    {registry, fact, event} = inbox_work(f)
    article = Repo.get!(CMS.Model.Article, fact.target_ref)
    assert {:ok, item} = CMS.Articles.trash(article, f.author, community: f.community)
    work = Repo.get_by!(WorkItem, event_id: event.id, listener_key: "isolated_subs_inbox")
    assert {:ok, claimed} = WorkItems.claim(work.id)

    assert {:ok,
            [
              %WorkItem{status: :pending, last_error_code: "subs_match_source_unavailable"} =
                pending
            ]} =
             Runner.run(registry, :isolated_subs_inbox, [claimed])

    assert {:ok, rule} = Subs.current_community(f.community, reader)
    assert {:ok, %{current: paused}} = change_choice(f.community, reader, rule, :pause)
    assert {:ok, _} = change_choice(f.community, reader, paused, :resume)

    assert {:ok, _} =
             CMS.Articles.restore_trashed_receipt(item.hash_id, f.author,
               command_id: Ecto.UUID.generate(),
               community_id: f.community.id,
               thread: :post
             )

    assert_replayed_handoff(registry, event.id, %{})
    # 仅推进本次退避工作的到期时间，保留领取代次及原身份。
    Repo.update!(
      Ecto.Changeset.change(pending, available_at: DateTime.add(DateTime.utc_now(:second), -1))
    )

    assert {:ok, claimed} = WorkItems.claim(pending.id)

    assert {:ok, [%WorkItem{status: :completed, event_id: event_id}]} =
             Runner.run(registry, :isolated_subs_inbox, [claimed])

    assert event_id == event.id
    assert {:ok, %{notification: 0}} = NotificationRead.summary(reader.id)
    assert [%Match{active_period: period}] = matches(fact)
    assert period == rule.active_period
  end

  test "已入箱的旧区间在暂停恢复或取消重订后只撤销原依据", f do
    reader = subscription_only_reader(f)

    for action <- [:pause, :cancel] do
      {:ok, rule} = Subs.current_community(f.community, reader)
      {registry, fact, _} = inbox_work(f)
      assert {:ok, [%WorkItem{status: :completed}]} = inbox_next(registry)
      assert {:ok, %{notification: 1}} = NotificationRead.summary(reader.id)
      id = Ecto.UUID.generate()
      params = %{action: action, subscription_id: rule.subscription_id, revision: rule.revision}
      assert {:ok, %{current: stopped}} = Subs.update_community(f.community, reader, id, params)

      if action == :pause do
        assert {:ok, _} = change_choice(f.community, reader, stopped, :resume)
      else
        choose_reader(f, reader)
      end

      assert {:ok, _} = Subs.update_community(f.community, reader, id, params)

      assert_recheck(
        registry,
        fact,
        reader,
        Repo.get_by!(CommandReceipt, command_id: id).operation_ref
      )
    end
  end

  test "模块重开和原绑定终止均撤销已入箱旧资格", f do
    reader = subscription_only_reader(f)
    {registry, fact, _} = inbox_work(f)
    assert {:ok, [%WorkItem{status: :completed}]} = inbox_next(registry)

    close_id = Ecto.UUID.generate()

    for enabled <- [false, true] do
      assert {:ok, _} =
               CMS.Dashboard.update_for_operations(
                 f.community,
                 :enable,
                 %{post: enabled},
                 if(enabled, do: Ecto.UUID.generate(), else: close_id)
               )
    end

    assert_recheck(registry, fact, reader, close_id)
    {registry, fact, _} = inbox_work(f)
    assert {:ok, [%WorkItem{status: :completed}]} = inbox_next(registry)
    assert {:ok, _} = move(f, community_without_domain(f.author), fact)

    assert_recheck(
      registry,
      fact,
      reader,
      Repo.get!(BindingInstance, fact.scope_ref).close_operation_ref
    )
  end

  test "撤权回滚不留事件，先撤后投不能复活原站内资格", f do
    reader = subscription_only_reader(f)
    {registry, fact, _} = inbox_work(f)
    {:ok, rule} = Subs.current_community(f.community, reader)
    id = Ecto.UUID.generate()

    assert {:error, {:forced, operation}} =
             Repo.transact_result(fn ->
               assert {:ok, _} = change_choice(f.community, reader, rule, :pause, id)
               operation = Repo.get_by!(CommandReceipt, command_id: id).operation_ref

               assert Repo.get_by!(Event,
                        type: "subs_match_recheck_scope",
                        operation_ref: operation
                      )

               {:error, {:forced, operation}}
             end)

    assert {:ok, ^rule} = Subs.current_community(f.community, reader)
    refute Repo.get_by(CommandReceipt, command_id: id)
    refute Repo.get_by(Event, type: "subs_match_recheck_scope", operation_ref: operation)
    assert {:ok, %{current: paused}} = change_choice(f.community, reader, rule, :pause, id)
    assert {:ok, _} = change_choice(f.community, reader, paused, :resume)

    assert_recheck(
      registry,
      fact,
      reader,
      Repo.get_by!(CommandReceipt, command_id: id).operation_ref
    )

    assert {:ok, [%WorkItem{status: :completed}]} = inbox_next(registry)
    assert {:ok, %{notification: 0}} = NotificationRead.summary(reader.id)
  end

  test "已读历史在撤销原订阅后继续按原范围授权读取", f do
    reader = subscription_only_reader(f)
    {registry, fact, event} = inbox_work(f)
    assert {:ok, [%WorkItem{status: :completed}]} = inbox_next(registry)

    page = fn access ->
      NotificationRead.page(reader.id, "notification", 10, nil, fact.scope_ref, access)
    end

    assert {:ok, %{entries: [%{read_ref: ref}]}} =
             with_inbox_access(registry, event, reader, page)

    assert {:ok, 1} =
             with_inbox_access(
               registry,
               event,
               reader,
               &NotificationRead.confirm(reader.id, ref, &1)
             )

    {:ok, rule} = Subs.current_community(f.community, reader)
    id = Ecto.UUID.generate()
    assert {:ok, _} = change_choice(f.community, reader, rule, :cancel, id)

    assert_recheck(
      registry,
      fact,
      reader,
      Repo.get_by!(CommandReceipt, command_id: id).operation_ref
    )

    assert {:ok, %{entries: [%{unread: false}]}} =
             with_inbox_access(registry, event, reader, page)
  end

  test "统一收件箱按 Gate 保留退订已读 P1 历史", f do
    reader = subscription_only_reader(f)
    {registry, fact, _event} = inbox_work(f)
    assert {:ok, [%WorkItem{status: :completed}]} = inbox_next(registry)

    page = fn -> Messaging.inbox_page(reader.id, :notification, 10, nil) end

    assert {:ok, %{entries: [%{id: message_id, read_ref: ref}]}} = page.()
    assert {:ok, %{affected_count: 1}} = Messaging.confirm_inbox(reader.id, ref)

    {:ok, rule} = Subs.current_community(f.community, reader)
    id = Ecto.UUID.generate()
    assert {:ok, _} = change_choice(f.community, reader, rule, :cancel, id)

    assert {:ok, %{entries: [%{id: ^message_id, read: true}]}} = page.()

    assert_recheck(
      registry,
      fact,
      reader,
      Repo.get_by!(CommandReceipt, command_id: id).operation_ref
    )

    assert {:ok, %{entries: [%{id: ^message_id, read: true}]}} = page.()
    assert {:error, _} = Messaging.confirm_inbox(f.author.id, ref)
    assert {:ok, _} = move(f, community_without_domain(f.author), fact)
    assert_no_original_publication(page.())
  end

  test "统一收件箱在退订后不保留未读 P1", f do
    reader = subscription_only_reader(f)
    {registry, fact, _event} = inbox_work(f)
    assert {:ok, [%WorkItem{status: :completed}]} = inbox_next(registry)
    page = fn -> Messaging.inbox_page(reader.id, :notification, 10, nil) end
    assert {:ok, %{entries: [%{read: false}]}} = page.()

    {:ok, rule} = Subs.current_community(f.community, reader)
    id = Ecto.UUID.generate()
    assert {:ok, _} = change_choice(f.community, reader, rule, :cancel, id)
    assert_no_original_publication(page.())

    assert_recheck(
      registry,
      fact,
      reader,
      Repo.get_by!(CommandReceipt, command_id: id).operation_ref
    )

    assert {:ok, %{entries: []}} = page.()
  end

  test "有真实直接提及但其独立渠道依据未接入时保留待核验", f do
    {registry, _, _} = inbox_work(f)
    simulate_missing_channel(f.reader)

    {result, sample} =
      SqlCapture.capture("pending", "subs_match_inbox", fn -> inbox_next(registry) end)

    assert {:ok,
            [%WorkItem{status: :pending, last_error_code: "subs_match_direct_evidence_pending"}]} =
             result

    refute Enum.any?(sample.queries, &(&1.verb == "INSERT"))
    report_inbox_sql(:direct_pending, sample)
  end

  test "Match 领取之后移动原绑定会终止旧站内工作", f do
    {registry, fact, _event} = inbox_work(f)
    assert {:ok, _} = move(f, community_without_domain(f.author), fact)
    assert {:ok, [%WorkItem{status: :completed}]} = inbox_next(registry)
    assert [%Match{}] = matches(fact)
    assert {:ok, %{notification: 0, mention: 0}} = NotificationRead.summary(f.reader.id)
  end

  test "Match 领取之后暂停恢复或取消重订均不追认原发生", f do
    {registry, _, _} = inbox_work(f)
    assert {:ok, %{current: paused}} = change_choice(f.community, f.reader, f.rule, :pause)
    assert {:ok, %{current: resumed}} = change_choice(f.community, f.reader, paused, :resume)
    assert {:ok, [%WorkItem{status: :completed}]} = inbox_next(registry)

    {registry, _, _} = inbox_work(f)
    assert {:ok, _} = change_choice(f.community, f.reader, resumed, :cancel)
    choose_reader(f, f.reader)
    assert {:ok, [%WorkItem{status: :completed}]} = inbox_next(registry)
    assert {:ok, %{notification: 0, mention: 0}} = NotificationRead.summary(f.reader.id)
  end

  test "Match 交接篡改原发生身份时终止", f do
    {registry, _, event} = inbox_work(f)
    payload = Map.put(event.payload, "occurrence_ref", Ecto.UUID.generate())
    Repo.update!(Ecto.Changeset.change(event, payload: payload))

    assert {:ok, [%WorkItem{status: :failed, last_error_code: "match_conflict"}]} =
             inbox_next(registry)
  end

  test "草稿镜像缺域时首次发布保留原域证明并匹配原范围", f do
    destination = community_without_domain(f.author)
    {fact, event} = publish_mirrored_draft(f, f.community, destination)
    assert fact.community_ref == f.community.ref
    assert fact.rule_boundary == f.rule.boundary

    registry = PostPublicationJoint.registry!()
    assert {:ok, _} = EventHub.handoff(registry, event.id, %{})
    assert {:ok, [%WorkItem{status: :completed}]} = scan_next(registry)
    assert [%Match{community_ref: ref, condition_id: condition_id}] = matches(fact)
    assert ref == f.community.ref
    assert condition_id == f.rule.condition_id
  end

  test "草稿原域缺失时不借用镜像域证明", f do
    origin = community_without_domain(f.author)
    {fact, _event} = publish_mirrored_draft(f, origin, f.community)
    assert fact.community_ref == origin.ref
    assert is_nil(fact.rule_boundary)
    assert is_nil(fact.post_generation)
    assert is_nil(fact.post_enabled_from_boundary)
  end

  test "镜像到无规则域的社区后仍扫描原公开范围", f do
    for _ <- 1..4, do: choose_reader(f)
    {fact, root} = scan_source(f)
    registry = PostPublicationJoint.registry!()
    destination = community_without_domain(f.author)

    assert {:ok, _} =
             CMS.Articles.mirror(
               destination,
               fact.target_ref,
               [],
               f.author,
               f.community,
               Ecto.UUID.generate()
             )

    assert {:ok, handoff} = EventHub.handoff(registry, root.id, %{})
    assert {:ok, [%WorkItem{status: :completed}]} = scan_next(registry)
    assert length(matches(fact)) == 4
    sweep_scan_page(registry, root)
    assert {:ok, [%WorkItem{status: :completed}]} = scan_next(registry)
    assert {:ok, ^handoff} = EventHub.handoff(registry, root.id, %{})
    assert {:ok, []} = scan_next(registry)

    found = matches(fact)
    assert length(found) == 5
    assert length(Enum.uniq_by(found, & &1.condition_id)) == 5

    assert Enum.all?(found, fn match ->
             match.community_ref == f.community.ref and match.scope_ref == fact.scope_ref and
               match.source_event_id == root.id
           end)

    assert Repo.all(from(p in PostPublication, where: p.target_ref == ^fact.target_ref)) == [fact]
  end

  test "原规则域不可用时不匹配，原绑定终止后停止重试", f do
    {fact, root} = scan_source(f)
    registry = PostPublicationJoint.registry!()
    destination = community_without_domain(f.author)

    RuleDomain
    |> Repo.get!(f.community.ref)
    |> Ecto.Changeset.change(
      retired_at: DateTime.utc_now(:second),
      post_enabled_from_boundary: nil
    )
    |> Repo.update!()

    assert {:ok, _} = EventHub.handoff(registry, root.id, %{})

    assert {:ok,
            [%WorkItem{status: :pending, last_error_code: "post_scan_source_unavailable"} = work]} =
             scan_next(registry)

    assert matches(fact) == []
    assert {:ok, _} = move(f, destination, fact)

    Repo.update!(
      Ecto.Changeset.change(work, available_at: DateTime.add(DateTime.utc_now(:second), -1))
    )

    assert {:ok, [%WorkItem{status: :completed}]} = scan_next(registry)
    assert matches(fact) == []
    refute Repo.get_by(Event, type: "subs_post_scan_page", causation_id: root.id)
  end

  test "来源选版身份冲突时不建立 Match 或扫描游标", f do
    {fact, root} = scan_source(f)
    registry = PostPublicationJoint.registry!()
    forged = Map.put(root.payload, "selection_ref", Ecto.UUID.generate())
    Repo.update!(Ecto.Changeset.change(root, payload: forged))

    assert {:ok, _} = EventHub.handoff(registry, root.id, %{})

    assert {:ok, [%WorkItem{status: :failed, last_error_code: "post_scan_conflict"}]} =
             scan_next(registry)

    assert matches(fact) == []
    refute Repo.get_by(Event, type: "subs_post_scan_page", causation_id: root.id)
  end

  @tag committed: true
  @tag skip: System.get_env("TEST_REF_ISOLATED") != "1"
  test "撤销原绑定先提交：等待中的扫描不领取任何 Match" do
    with_committed_source(fn f, destination, fact, root, registry, lost ->
      parent = self()

      revoke =
        connection_task(:revoke, fn ->
          Repo.transact_result(fn ->
            {:ok, _} = move(f, destination, fact)
            hold(parent, :revoked)
            {:ok, :revoked}
          end)
        end)

      assert_receive {:revoke, revoker_db}, 5_000
      assert_receive {:revoked, revoker}, 5_000
      claim = reclaim(lost)

      scan =
        connection_task(:scan, fn ->
          SqlCapture.capture("revoke-first", "subs_post_scan", fn ->
            Runner.run(registry, :subs_post_publication, [claim])
          end)
        end)

      assert_receive {:scan, scanner_db}, 5_000
      assert blocked_by?(scanner_db, revoker_db)
      send(revoker, :commit)
      assert {:ok, :revoked} = Task.await(revoke, 10_000)
      assert {{:ok, [%WorkItem{status: :pending} = deferred]}, sql} = Task.await(scan, 10_000)
      assert deferred.last_error_code == "post_scan_source_unavailable"
      refute Enum.any?(sql.queries, &(&1.source in ["conditions", "matches"]))
      report_scan_sql("revoke-first", sql)
      assert matches(fact) == []

      # The binding set changed while the scan was taking locks. Its fresh
      # attempt must see the closed original scope, not the destination.
      Repo.update!(
        Ecto.Changeset.change(deferred, available_at: DateTime.add(DateTime.utc_now(:second), -1))
      )

      retry = reclaim(deferred)

      {result, retry_sql} =
        SqlCapture.capture("revoke-first-retry", "subs_post_scan", fn ->
          Runner.run(registry, :subs_post_publication, [retry])
        end)

      assert {:ok, [%WorkItem{status: :completed}]} = result
      refute Enum.any?(retry_sql.queries, &(&1.source in ["conditions", "matches"]))
      report_scan_sql("revoke-first-retry", retry_sql)
      assert matches(fact) == []
      refute Repo.get_by(Event, type: "subs_post_scan_page", causation_id: root.id)
      assert_original(fact, root, registry, lost)
    end)
  end

  @tag committed: true
  @tag skip: System.get_env("TEST_REF_ISOLATED") != "1"
  test "扫描先提交：撤销等待本页，续页重新核验原绑定" do
    with_committed_source(fn f, destination, fact, root, registry, lost ->
      parent = self()
      claim = reclaim(lost)
      handler = {__MODULE__, make_ref()}

      assert :ok =
               :telemetry.attach(
                 handler,
                 Repo.config()[:telemetry_prefix] ++ [:query],
                 &__MODULE__.hold_after_match/4,
                 parent
               )

      try do
        scan =
          connection_task(:scan, fn ->
            Process.put(handler_key(), true)

            SqlCapture.capture("scan-first", "subs_post_scan", fn ->
              Runner.run(registry, :subs_post_publication, [claim])
            end)
          end)

        assert_receive {:scan, scanner_db}, 5_000
        assert_receive {:match_inserted, scanner}, 5_000

        revoke = connection_task(:revoke, fn -> move(f, destination, fact) end)
        assert_receive {:revoke, revoker_db}, 5_000
        assert blocked_by?(revoker_db, scanner_db)
        assert matches(fact) == []
        send(scanner, :commit)
        assert {{:ok, [%WorkItem{status: :completed}]}, sql} = Task.await(scan, 10_000)
        assert Enum.count(sql.queries, &(&1.source == "conditions")) == 1
        report_scan_sql("scan-first", sql)
        assert {:ok, _} = Task.await(revoke, 10_000)
      after
        :telemetry.detach(handler)
      end

      first = matches(fact)
      assert length(first) == 4
      assert Enum.all?(first, &(&1.source_event_id == root.id))
      page = Repo.get_by!(Event, type: "subs_post_scan_page", causation_id: root.id)
      next = claim_event(registry, page)

      {result, sql} =
        SqlCapture.capture("next-after-revoke", "subs_post_scan", fn ->
          Runner.run(registry, :subs_post_publication, [next])
        end)

      assert {:ok, [%WorkItem{status: :completed}]} = result
      refute Enum.any?(sql.queries, &(&1.source in ["conditions", "matches"]))
      report_scan_sql("next-after-revoke", sql)
      assert matches(fact) == first
      refute Repo.get_by(Event, type: "subs_post_scan_page", causation_id: page.id)
      assert_original(fact, root, registry, lost)
    end)
  end

  defp with_committed_source(run) do
    Sandbox.unboxed_run(Repo, fn ->
      f = fixture()
      for _ <- 1..4, do: choose_reader(f)
      destination = community_without_domain(f.author)
      command = Ecto.UUID.generate()
      assert {:ok, post} = publish(f, command)
      {fact, root, _, _} = evidence(f, post.id, command)
      assert {:ok, %{id: id}} = publish(f, command)
      assert id == fact.target_ref
      registry = PostPublicationJoint.registry!()

      try do
        lost = claim_event(registry, root)

        Repo.update!(
          Ecto.Changeset.change(lost, lease_until: DateTime.add(DateTime.utc_now(:second), -1))
        )

        assert {:error, :stale_claim} = Runner.run(registry, :subs_post_publication, [lost])
        run.(f, destination, fact, root, registry, lost)
      after
        clear_scan_events(fact, root)
      end
    end)
  end

  defp clear_scan_events(fact, root) do
    Repo.delete_all(from(m in Match, where: m.occurrence_ref == ^fact.occurrence_ref))

    # 双连接迁移另有操作身份，只清理这个原绑定产生的撤权意图。
    close =
      from(i in BindingInstance,
        where: i.id == ^fact.scope_ref and not is_nil(i.close_operation_ref),
        select: i.close_operation_ref
      )

    events =
      from(e in Event,
        where: e.operation_ref == ^root.operation_ref,
        where:
          e.type in [
            "post_first_visible",
            "subs_match_created",
            "subs_post_scan_page",
            "post_direct_requested"
          ],
        or_where: e.type == "subs_match_recheck_scope" and e.operation_ref in subquery(close)
      )

    Repo.delete_all(
      from(w in WorkItem, where: w.event_id in subquery(from(e in events, select: e.id)))
    )

    Repo.delete_all(events)
  end

  defp claim_event(registry, event) do
    assert {:ok, _} = EventHub.handoff(registry, event.id, %{})
    work = Repo.get_by!(WorkItem, event_id: event.id, listener_key: "subs_post_publication")
    assert {:ok, claim} = WorkItems.claim(work.id)
    claim
  end

  defp reclaim(lost) do
    assert {:ok, claim} = WorkItems.claim(lost.id)
    assert claim.claim_generation == lost.claim_generation + 1
    claim
  end

  defp assert_original(fact, root, registry, lost) do
    assert {:error, :stale_claim} = Runner.run(registry, :subs_post_publication, [lost])
    assert Repo.all(from(p in PostPublication, where: p.target_ref == ^fact.target_ref)) == [fact]

    assert Repo.all(
             from(e in Event,
               where: e.type == "post_first_visible" and e.operation_ref == ^root.operation_ref,
               select: e.id
             )
           ) == [root.id]
  end

  defp assert_no_original_publication({:ok, %{entries: []}}), do: :ok

  defp assert_no_original_publication(result) do
    assert {:error, %{reason: :inbox_unavailable}} = result
  end

  defp move(f, destination, fact) do
    CMS.Articles.move(
      f.community,
      destination,
      fact.target_ref,
      [],
      f.author,
      Ecto.UUID.generate()
    )
  end

  defp connection_task(role, run) do
    parent = self()

    Task.async(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.checkout(fn ->
          pid =
            Repo.one!(
              from(a in "pg_stat_activity",
                where: a.pid == fragment("pg_backend_pid()"),
                select: a.pid
              )
            )

          send(parent, {role, pid})
          run.()
        end)
      end)
    end)
  end

  defp blocked_by?(waiter, holder) do
    refute waiter == holder

    Enum.any?(1..250, fn _ ->
      blocked =
        Repo.exists?(
          from(a in "pg_stat_activity",
            where: a.pid == ^waiter and fragment("? = ANY(pg_blocking_pids(?))", ^holder, a.pid)
          )
        )

      unless blocked, do: Process.sleep(20)
      blocked
    end)
  end

  def hold_after_match(_, _, %{source: "matches", query: "INSERT" <> _}, parent) do
    if Process.delete(handler_key()), do: hold(parent, :match_inserted)
  end

  def hold_after_match(_, _, _, _), do: :ok

  defp handler_key, do: {__MODULE__, :hold_after_match}

  defp hold(parent, stage) do
    send(parent, {stage, self()})

    receive do
      :commit -> :ok
    after
      10_000 -> raise "timed out at #{stage}"
    end
  end

  defp report_scan_sql(label, sql) do
    if System.get_env("SUBS_MATCH_SQL") == "1" do
      IO.inspect({label, SqlCapture.counts(sql.queries), sql.elapsedUs},
        label: "Concurrent Post scan SQL"
      )
    end
  end

  defp choose_reader(f) do
    {:ok, reader} = scan_user()
    choose_reader(f, reader)
  end

  # Committed fixtures must remain distinct across repeat runs with the same seed.
  defp scan_user do
    login = scan_slug()
    db_insert(:user, %{login: login, email: "#{login}@example.com"})
  end

  defp scan_community(author) do
    slug = scan_slug()
    mock_community(author, %{slug: slug, aka: slug, title: slug})
  end

  defp community_without_domain(author) do
    Application.put_env(:groupher_server, :subs_community_commands, false)

    try do
      assert {:ok, community} = scan_community(author)
      refute Repo.get(RuleDomain, community.ref)
      community
    after
      Application.put_env(:groupher_server, :subs_community_commands, true)
    end
  end

  defp scan_slug do
    unique = Ecto.UUID.generate() |> String.replace("-", "") |> binary_part(0, 16)
    "p1" <> unique
  end

  defp choose_reader(f, reader) do
    rule = %{subscription_id: 0, revision: 0}
    assert {:ok, %{current: current}} = change_choice(f.community, reader, rule, :select)
    {reader, current}
  end

  defp change_choice(community, reader, rule, action, id \\ Ecto.UUID.generate()) do
    Subs.update_community(community, reader, id, %{
      action: action,
      subscription_id: rule.subscription_id,
      revision: rule.revision
    })
  end

  defp scan_source(f) do
    command = Ecto.UUID.generate()
    assert {:ok, post} = publish(f, command)
    {fact, root, _, _} = evidence(f, post.id, command)
    {fact, root}
  end

  defp subscription_only_reader(f) do
    assert {:ok, _} = change_choice(f.community, f.reader, f.rule, :cancel)
    {reader, _} = choose_reader(f)
    reader
  end

  # 独立验收仅覆盖这一个 P1。先锁真实来源，再进入 NotificationRead 的收件人锁。
  defp with_inbox_access(registry, event, reader, read) do
    Repo.transact_result(fn ->
      with {:ok, root} <-
             EventHub.source_event(registry, event.causation_id, :post_first_visible, 1) do
        source = PostPublicationScan.locked_source(root)
        read.(fn ids -> inbox_visibility(source, root.payload, ids, reader.id) end)
      end
    end)
  end

  defp inbox_visibility({:ok, fact, _}, _payload, ids, recipient) do
    visible =
      Repo.all(
        from(n in "notice_facts",
          where:
            n.id in ^ids and n.recipient_id == ^recipient and n.scope_type == "binding" and
              n.scope_ref == ^fact.scope_ref and n.occurrence_type == "publication" and
              n.occurrence_ref == ^fact.occurrence_ref,
          select: n.id
        ),
        prefix: "messaging"
      )

    {:ok, fact.scope_ref, MapSet.new(visible)}
  end

  defp inbox_visibility({:error, :post_scan_terminated}, payload, _ids, _recipient) do
    {:ok, payload.scope_ref, MapSet.new()}
  end

  defp inbox_visibility({:error, _}, _payload, _ids, _recipient), do: {:error, :unavailable}

  defp report_inbox_sql(path, sample) do
    slowest =
      sample.queries
      |> Enum.sort_by(& &1.queryUs, :desc)
      |> Enum.take(3)
      |> Enum.map(&Map.take(&1, [:source, :caller, :fingerprint, :queryUs]))

    IO.inspect({path, SqlCapture.counts(sample.queries), sample.elapsedUs, slowest},
      label: "Subs inbox SQL"
    )
  end

  defp simulate_missing_channel(reader) do
    alias Messaging.DirectPreferences.Proof

    assert {1, _} =
             Repo.update_all(from(p in Proof, where: p.recipient_id == ^reader.id),
               set: [generation: nil, enabled: nil, operation_ref: nil]
             )
  end

  defp inbox_work(f) do
    registry = PostPublicationJoint.registry!()
    {fact, root} = scan_source(f)
    assert {:ok, _} = EventHub.handoff(registry, root.id, %{})
    assert {:ok, [%WorkItem{status: :completed}]} = scan_next(registry)
    assert [%Match{} = match] = matches(fact)
    event = Repo.get_by!(Event, type: "subs_match_created", suboperation_ref: match.match_ref)
    assert event.causation_id == root.id
    assert {:ok, _} = EventHub.handoff(registry, event.id, %{})
    {registry, fact, event}
  end

  defp recheck_children(event) do
    Repo.all(from(e in Event, where: e.causation_id == ^event.id))
  end

  defp scan_nine(f, registry) do
    {fact, root} = scan_source(f)

    Enum.reduce(1..3, root, fn _, page ->
      assert {:ok, _} = EventHub.handoff(registry, page.id, %{})
      assert {:ok, [%WorkItem{status: :completed}]} = scan_next(registry)
      Repo.get_by(Event, type: "subs_post_scan_page", causation_id: page.id)
    end)

    found = matches(fact)
    assert length(found) == 9
    found
  end

  defp consume_recheck(registry, event) do
    assert {:ok, handoff} = EventHub.handoff(registry, event.id, %{})

    assert {:ok, [%WorkItem{status: :completed}]} =
             EventHub.consume(registry, :isolated_subs_recheck, 0, 1)

    assert {:ok, ^handoff} = EventHub.handoff(registry, event.id, %{})
  end

  defp assert_recheck(registry, fact, reader, operation) do
    scope = Repo.get_by!(Event, type: "subs_match_recheck_scope", operation_ref: operation)
    consume_recheck(registry, scope)
    [match] = matches(fact)
    event = Repo.get_by!(Event, type: "subs_match_recheck", suboperation_ref: match.match_ref)
    assert event.causation_id == scope.id
    assert event.payload["source_event_id"] == match.source_event_id
    assert {:ok, handoff} = EventHub.handoff(registry, event.id, %{})

    {result, sample} =
      SqlCapture.capture("recheck", "subs_match_recheck", fn ->
        EventHub.consume(registry, :isolated_subs_recheck, 0, 1)
      end)

    assert {:ok, [%WorkItem{status: :completed}]} = result
    report_inbox_sql(:recheck, sample)
    assert {:ok, ^handoff} = EventHub.handoff(registry, event.id, %{})
    assert {:ok, %{notification: 0}} = NotificationRead.summary(reader.id)
    assert [^match] = matches(fact)
    assert Repo.get!(PostPublication, fact.occurrence_ref) == fact
  end

  defp inbox_next(registry), do: EventHub.consume(registry, :isolated_subs_inbox, 0, 1)

  defp sweep_scan_page(registry, parent) do
    page = Repo.get_by!(Event, type: "subs_post_scan_page", causation_id: parent.id)

    assert Enum.any?(1..20, fn _ ->
             assert {:ok, _} = EventHub.sweep(registry)

             Repo.get_by(WorkItem, event_id: page.id, listener_key: "subs_post_publication") !=
               nil
           end)

    page
  end

  defp restore_with_scan(f, item, root) do
    id = Ecto.UUID.generate()

    assert {:ok, recovery} =
             Repo.transact_result(fn ->
               assert {:ok, _} =
                        CMS.Articles.restore_trashed_receipt(item.hash_id, f.author,
                          command_id: id,
                          community_id: f.community.id,
                          thread: :post
                        )

               receipt = Repo.get_by!(CommandReceipt, command_id: id)
               lifecycle = Repo.get_by!(CMS.Model.ArticleLifecycle, article_id: item.article_id)
               assert {:ok, recovery} = PostRecovery.register(root, receipt, lifecycle.version)
               assert {:ok, ^recovery} = PostRecovery.register(root, receipt, lifecycle.version)
               {:ok, recovery}
             end)

    assert {:ok, _} =
             CMS.Articles.restore_trashed_receipt(item.hash_id, f.author,
               command_id: id,
               community_id: f.community.id,
               thread: :post
             )

    assert recovery.meta.operation_ref ==
             Repo.get_by!(CommandReceipt, command_id: id).operation_ref

    recovery
  end

  defp assert_replayed_handoff(registry, id, items) do
    record = Repo.get!(Event, id)
    assert record.dispatch_status == :dispatched
    assert EventHub.handoff(registry, id, items) == {:ok, record.handoff}
    assert Repo.get!(Event, id) == record
  end

  defp run_recovery(source) do
    work = Repo.get_by!(WorkItem, event_id: source.id, listener_key: "isolated_subs_recovery")
    assert {:ok, claim} = WorkItems.claim(work.id)
    Runner.run(PostRecovery.registry!(), :isolated_subs_recovery, [claim])
  end

  defp scan_work(page) do
    Repo.get_by!(WorkItem, event_id: page.id, listener_key: "subs_post_publication")
  end

  defp scan_next(registry), do: EventHub.consume(registry, :subs_post_publication, 0, 1)

  defp matches(fact) do
    Repo.all(
      from(m in Match, where: m.occurrence_ref == ^fact.occurrence_ref, order_by: m.condition_id)
    )
  end

  defp publish_mirrored_draft(f, origin, destination) do
    assert {:ok, %{article: article, working_copy: work}} =
             CMS.Articles.create_article(
               origin,
               :post,
               Map.take(f.attrs, [:title, :body_bag]),
               f.author,
               command_id: Ecto.UUID.generate()
             )

    assert {:ok, _} =
             CMS.Articles.mirror(
               destination,
               article.id,
               [],
               f.author,
               origin,
               Ecto.UUID.generate()
             )

    command = Ecto.UUID.generate()

    publish = fn ->
      CMS.Articles.publish_article(
        article,
        origin,
        %{working_copy_id: work.id, revision: work.revision},
        nil,
        f.author,
        command
      )
    end

    {result, fresh} = SqlCapture.capture("draft_first", "post_publication_joint", publish)
    assert {:ok, %{snapshot: %{id: snapshot_id}}} = result
    {fact, event, _, _} = original = evidence(f, article.id, command)
    assert fact.selection_ref == snapshot_id

    {replayed, replay} = SqlCapture.capture("draft_replay", "post_publication_joint", publish)
    assert {:ok, %{snapshot: %{id: ^snapshot_id}}} = replayed
    assert evidence(f, article.id, command) == original

    assert [domain] = Enum.filter(fresh.queries, &(&1.source == "rule_domains"))
    assert domain.rows == 1

    assert Enum.any?(fresh.queries, fn query ->
             query.source == "community_lifecycles" and query.rows == 2 and
               query.sequence < domain.sequence
           end)

    assert Enum.any?(fresh.queries, &(&1.source == "articles" and &1.sequence > domain.sequence))

    refute Enum.any?(replay.queries, fn query ->
             query.source == "rule_domains" or (query.verb == "INSERT" and query.rows != 0)
           end)

    for sample <- [fresh, replay] do
      IO.inspect(
        {origin.ref == f.community.ref, SqlCapture.counts(sample.queries)["sql-count"],
         sample.elapsedUs},
        label: "P1 draft SQL"
      )
    end

    {fact, event}
  end

  defp publish(f, command) do
    create_published_article(f.community, :post, f.attrs, f.author, command_id: command)
  end

  defp evidence(f, id, command) do
    command_receipt = Repo.get_by!(CommandReceipt, command_id: command)
    operation = command_receipt.operation_ref
    selection = Repo.get_by!(ArticleEvent, operation_ref: operation, type: :publish)
    fact = Repo.get_by!(PostPublication, target_ref: id)
    assert fact.operation_ref == operation
    assert fact.selection_ref == selection.after_snapshot_id
    event = Repo.get_by!(Event, type: "post_first_visible", operation_ref: operation)
    mention_edge = Repo.get_by!(Relation, source_article_id: id, target_user_id: f.reader.id)
    receipt = Repo.get_by!(Receipt, instance_id: mention_edge.id, scope_ref: fact.scope_ref)
    assert receipt.recipient_id == f.reader.id
    {fact, event, mention_edge, receipt}
  end
end
