defmodule GroupherServer.Test.Query.Accounts.TopicInboxJointTest do
  @moduledoc "真实发布与话题命令经过原事件进入统一站内。"
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.{CMS, EventHub, Performance, Subs}
  alias Performance.SqlCapture
  alias CMS.Model.CommandReceipt
  alias Subs.TopicInbox

  @diagnostic_key {__MODULE__, :ci_case_counters}

  @list """
  query PagedNotifications($pagi: PagiInput!) {
    pagedNotifications(pagi: $pagi) { entries { id read readRef } }
  }
  """
  @summary """
  query ViewerMailbox { me { mailbox { unreadTotalCount } } }
  """
  @mark """
  mutation MarkRead($reference: String!) {
    markRead(reference: $reference) { state affectedCount }
  }
  """

  setup tags do
    start_case_diagnostic(tags)

    if tags[:controlled] do
      previous = Application.fetch_env!(:groupher_server, :event_hub_live_scopes)
      option = Application.fetch_env(:groupher_server, :event_hub_live_topics)
      recovery = Application.fetch_env(:groupher_server, :post_subscription_recovery_seconds)

      on_exit(fn ->
        Application.put_env(:groupher_server, :event_hub_live_scopes, previous)

        case option do
          {:ok, value} -> Application.put_env(:groupher_server, :event_hub_live_topics, value)
          :error -> Application.delete_env(:groupher_server, :event_hub_live_topics)
        end

        case recovery do
          {:ok, value} ->
            Application.put_env(:groupher_server, :post_subscription_recovery_seconds, value)

          :error ->
            Application.delete_env(:groupher_server, :post_subscription_recovery_seconds)
        end

        EventHub.Registry.install!()
      end)

      Application.put_env(:groupher_server, :event_hub_live_scopes, [
        :direct_mentions,
        :post_subscriptions,
        :search
      ])

      Application.delete_env(:groupher_server, :event_hub_live_topics)
      EventHub.Registry.install!()
      refute Subs.Config.topics_enabled?()

      Application.put_env(:groupher_server, :event_hub_live_topics, true)
      refute Subs.Config.topics_enabled?()
      EventHub.Registry.install!()
      assert Subs.Config.topics_enabled?()
    else
      enable_fixture()
    end

    {:ok, author} = db_insert(:user)
    {:ok, recipient} = db_insert(:user)
    {:ok, other} = db_insert(:user)
    {:ok, site} = mock_community(author)
    %{author: author, recipient: recipient, other: other, site: site}
  end

  defp start_case_diagnostic(tags) do
    if System.get_env("CI") == "true" do
      owner = self()
      counters = :atomics.new(5, signed: false)
      id = {__MODULE__, :ci_case, make_ref()}
      started = System.monotonic_time()
      Process.put(@diagnostic_key, counters)

      on_exit(id, fn ->
        :telemetry.detach(id)

        # 从本文件 setup 开始，包含测试体及此回调前已执行的 teardown；
        # 不等同 ExUnit 原生用例时间，剩余时间也不直接视为等待。
        summary = case_diagnostic(counters, System.monotonic_time() - started, tags.line)
        IO.puts("TOPIC_CASE_DIAG " <> JSON.encode!(summary))
      end)

      :ok =
        :telemetry.attach(
          id,
          Repo.config()[:telemetry_prefix] ++ [:query],
          &__MODULE__.record_case_sql/4,
          {owner, counters}
        )
    end
  end

  @doc false
  def record_case_sql(_event, times, _metadata, {owner, counters}) do
    if self() == owner do
      :atomics.add(counters, 1, 1)
      add_case_time(counters, 2, Map.get(times, :query_time))
      add_case_time(counters, 3, Map.get(times, :queue_time))
      add_case_time(counters, 4, Map.get(times, :decode_time))
    end
  end

  defp add_case_time(counters, index, value) when is_integer(value) and value >= 0 do
    :atomics.add(counters, index, value)
  end

  defp add_case_time(_, _, _), do: :ok

  defp case_diagnostic(counters, elapsed, line) do
    micros = fn value -> System.convert_time_unit(value, :native, :microsecond) end
    wall = micros.(elapsed)
    query = micros.(:atomics.get(counters, 2))
    queue = micros.(:atomics.get(counters, 3))
    decode = micros.(:atomics.get(counters, 4))
    sleep = micros.(:atomics.get(counters, 5))

    %{
      case_line: line,
      wall_scope: "topic_setup_to_diagnostic_teardown",
      wall_us: wall,
      foreground_sql_count: :atomics.get(counters, 1),
      query_us: query,
      queue_us: queue,
      decode_us: decode,
      deadline_sleep_us: sleep,
      unattributed_wall_us: max(wall - query - queue - decode - sleep, 0)
    }
  end

  defp deadline_sleep(milliseconds) do
    case Process.get(@diagnostic_key) do
      nil ->
        Process.sleep(milliseconds)

      counters ->
        started = System.monotonic_time()

        try do
          Process.sleep(milliseconds)
        after
          :atomics.add(counters, 5, System.monotonic_time() - started)
        end
    end
  end

  defp enable_fixture do
    for key <- [:subs_community_commands, :isolated_topic_commands, :post_publication_joint] do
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

  test "原话题交接进入本人列表和摘要，读后退订保留历史", f do
    exercise(f, false, false)
  end

  test "同一原 P1 经 Gate 隐藏再恢复后，原已读行重新可见", f do
    exercise(f, true, false)
  end

  @tag :controlled
  test "启动快照通过真实 P1 与本人命令驱动话题投影和撤销", f do
    exercise(f, false, true)
  end

  @tag :controlled
  test "真实话题消费提交 matched 后即时唤醒，重放不重复登记", f do
    {root, _pending, registry} = topic_publication_fixture(f)
    previous = Application.fetch_env!(:groupher_server, :env)
    Application.put_env(:groupher_server, :env, :dev)
    on_exit(fn -> Application.put_env(:groupher_server, :env, previous) end)
    assert Oban.whereis(Oban) == nil
    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})
    consume(registry, root, :controlled_topic_scan)
    selection = selection_event(root)
    consume(registry, selection, :controlled_topic_scan)

    assert [_ | _] =
             Repo.all(
               from(e in EventHub.Model.Event,
                 where:
                   e.type == "subs_post_topic_matched" and e.operation_ref == ^root.operation_ref
               )
             )

    jobs = fn ->
      Repo.all(
        from(j in Oban.Job,
          where:
            j.worker == "GroupherServer.Jobs.EventHubWake" and
              j.args["operation_ref"] == ^root.operation_ref
        )
      )
    end

    assert [wake] = jobs.()

    {_result, sample} =
      SqlCapture.capture(Ecto.UUID.generate(), "topic.replay-wakeup", fn ->
        consume(registry, selection, :controlled_topic_scan, 0)
      end)

    refute Enum.any?(sample.queries, &(&1.source == "oban_jobs"))
    assert [^wake] = jobs.()
  end

  @tag :controlled
  test "首发跨页以条件身份续领，原范围与两个收件人各自去重", f do
    {root, pending, registry} = topic_publication_fixture(f, conditions_per_recipient: 17)
    selection = selection_event(root)
    consume(registry, root, :controlled_topic_scan)
    consume(registry, selection, :controlled_topic_scan)

    page =
      Repo.get_by!(EventHub.Model.Event,
        type: "subs_post_topic_scan_page",
        causation_id: selection.id
      )

    consume(registry, page, :controlled_topic_scan)
    consume(registry, page, :controlled_topic_scan, 0)

    rows = Repo.all(from(m in Subs.Model.Match, where: m.source_event_id == ^root.id))

    pending_work =
      Repo.get_by!(EventHub.Model.Event,
        type: "subs_post_topic_pending_condition",
        causation_id: selection.id
      )

    assert pending_work.payload["cursor"] == pending.condition_id
    refute Enum.any?(rows, &(&1.condition_id == pending.condition_id))
    assert length(rows) == 34
    assert length(Enum.uniq_by(rows, & &1.condition_id)) == 34
    assert Enum.uniq(Enum.map(rows, & &1.scope_ref)) == [root.payload["scope_ref"]]

    assert Enum.frequencies_by(rows, & &1.recipient_id) == %{
             f.recipient.id => 17,
             f.other.id => 17
           }

    for row <- Enum.sort_by(rows, & &1.condition_id, :desc) do
      event =
        Repo.get_by!(EventHub.Model.Event,
          type: "subs_post_topic_matched",
          suboperation_ref: row.match_ref
        )

      run_exact(registry, event, :completed, :isolated_topic_inbox)
    end

    assert {:ok, %{notification: 1}} =
             GroupherServer.Messaging.NotificationRead.summary(f.recipient.id)

    assert {:ok, %{notification: 1}} =
             GroupherServer.Messaging.NotificationRead.summary(f.other.id)
  end

  @tag :controlled
  test "普通恢复按原话题跨页处理，标签挂起且撤订重订不补收", f do
    set_recovery_wait(120)

    assert {:ok, _} =
             Subs.update_community(f.site, f.recipient, Ecto.UUID.generate(), %{
               action: :select,
               subscription_id: 0,
               revision: 0
             })

    assert {:ok, _} =
             Subs.update_community(f.site, f.author, Ecto.UUID.generate(), %{
               action: :select,
               subscription_id: 0,
               revision: 0
             })

    {root, pending, registry} = topic_publication_fixture(f, conditions_per_recipient: 17)
    post = Repo.get!(CMS.Model.Article, root.payload["target_ref"])
    assert {:ok, item} = CMS.Articles.trash(post, f.author, community: f.site)

    assert {:ok, choices} = Subs.Query.topics(f.site.ref, f.other.id)

    removed =
      Enum.find(choices, fn row ->
        [%{"filter" => filter}] = row.topic_query["sources"]
        filter["field"] == "title" and filter["value"] == "x"
      end)

    revision = hd(choices).revision
    identity = %{subscription_id: removed.subscription_id, revision: revision}

    cancel =
      Map.merge(identity, %{action: :cancel, condition_id: removed.condition_id, query: nil})

    assert {:ok, %{current: [updated | _]}} =
             Subs.update_topic(f.site, f.other, Ecto.UUID.generate(), cancel)

    later = %{action: :select, condition_id: 0, query: removed.topic_query}
    later = Map.merge(later, Map.take(updated, [:subscription_id, :revision]))
    assert {:ok, %{current: _}} = Subs.update_topic(f.site, f.other, Ecto.UUID.generate(), later)

    receipt = restore_topic_post(f, item)
    first = topic_recovery_event(receipt, "subs_post_topic_restore_page", "first")
    run_exact(registry, first, :completed)

    page =
      Repo.get_by!(EventHub.Model.Event,
        type: "subs_post_topic_restore_page",
        operation_ref: receipt.operation_ref,
        dispatch_status: :pending
      )

    run_exact(registry, page, :completed)
    assert {:ok, _} = EventHub.handoff(registry, first.id, %{})

    pending_event =
      topic_recovery_event(
        receipt,
        "subs_post_topic_restore_condition",
        "#{pending.condition_id}"
      )

    run_exact(registry, pending_event, :pending)

    deliveries =
      Repo.all(
        from(e in EventHub.Model.Event,
          where:
            e.type == "subs_post_topic_restore_match" and
              e.operation_ref == ^receipt.operation_ref
        )
      )

    assert length(deliveries) == 33
    for delivery <- deliveries, do: run_exact(registry, delivery, :completed)

    community = topic_recovery_event(receipt, "subs_post_restored", "first")
    run_exact(registry, community, :completed, :subs_post_publication)

    community_deliveries =
      Repo.all(
        from(e in EventHub.Model.Event,
          where: e.type == "subs_post_recovery_match" and e.causation_id == ^community.id
        )
      )

    assert length(community_deliveries) == 2

    for delivery <- community_deliveries,
        do: run_exact(registry, delivery, :completed, :subs_post_publication)

    assert {:ok, %{notification: 0}} =
             GroupherServer.Messaging.NotificationRead.summary(f.author.id)

    rows =
      Repo.all(
        from(m in Subs.Model.Match,
          where: m.source_event_id == ^root.id and m.authorization_type == :public_post_topic
        )
      )

    assert length(rows) == 33
    assert Enum.uniq(Enum.map(rows, & &1.scope_ref)) == [root.payload["scope_ref"]]
    refute Enum.any?(rows, &(&1.condition_id in [pending.condition_id, removed.condition_id]))

    assert Enum.frequencies_by(rows, & &1.recipient_id) == %{
             f.recipient.id => 17,
             f.other.id => 16
           }

    assert {:ok, %{entries: [_]}} =
             GroupherServer.Messaging.inbox_page(f.recipient.id, :notification, 10, nil)
  end

  @tag :controlled
  test "恢复保留已确认的暂停话题理由并交付仍有效的同发生理由", f do
    set_recovery_wait(120)
    {root, _pending, registry} = topic_publication_fixture(f)
    run_exact(registry, selection_event(root), :completed)

    [first | _] =
      Repo.all(
        from(m in Subs.Model.Match,
          where: m.source_event_id == ^root.id and m.recipient_id == ^f.recipient.id,
          order_by: m.condition_id
        )
      )

    event =
      Repo.get_by!(EventHub.Model.Event,
        type: "subs_post_topic_matched",
        suboperation_ref: first.match_ref
      )

    run_exact(registry, event, :completed, :isolated_topic_inbox)
    assert {:ok, choices} = Subs.Query.topics(f.site.ref, f.recipient.id)
    choice = Enum.find(choices, &(&1.condition_id == first.condition_id))

    assert {:ok, _} =
             Subs.update_topic(f.site, f.recipient, Ecto.UUID.generate(), %{
               action: :pause,
               subscription_id: choice.subscription_id,
               revision: choice.revision,
               condition_id: choice.condition_id,
               query: nil
             })

    post = Repo.get!(CMS.Model.Article, root.payload["target_ref"])
    assert {:ok, item} = CMS.Articles.trash(post, f.author, community: f.site)
    receipt = restore_topic_post(f, item)
    page = topic_recovery_event(receipt, "subs_post_topic_restore_page", "first")
    run_exact(registry, page, :completed)

    match_refs =
      Repo.all(
        from(m in Subs.Model.Match,
          where: m.source_event_id == ^root.id and m.recipient_id == ^f.recipient.id,
          where: m.match_ref != ^first.match_ref,
          select: m.match_ref
        )
      )

    [delivery | _] =
      Repo.all(
        from(e in EventHub.Model.Event,
          where:
            e.type == "subs_post_topic_restore_match" and
              e.operation_ref == ^receipt.operation_ref,
          where: e.suboperation_ref in ^match_refs,
          order_by: e.suboperation_ref
        )
      )

    run_exact(registry, delivery, :completed)

    assert {:ok, %{notification: 1}} =
             GroupherServer.Messaging.NotificationRead.summary(f.recipient.id)

    assert [nil] =
             Repo.all(
               from(r in "notice_reasons",
                 where: r.instance_ref == ^first.match_ref and not is_nil(r.confirmed_at),
                 select: r.revoked_at
               ),
               prefix: "messaging"
             )
  end

  @tag :controlled
  test "恢复排队后原绑定关闭时，话题工作终结且不换范围", f do
    set_recovery_wait(120)
    {root, _pending, registry} = topic_publication_fixture(f)
    post = Repo.get!(CMS.Model.Article, root.payload["target_ref"])
    assert {:ok, item} = CMS.Articles.trash(post, f.author, community: f.site)
    receipt = restore_topic_post(f, item)

    {:ok, destination} = mock_community(f.author)

    assert {:ok, _} =
             CMS.Articles.move(f.site, destination, post.id, [], f.author, Ecto.UUID.generate())

    first = topic_recovery_event(receipt, "subs_post_topic_restore_page", "first")
    run_exact(registry, first, :completed)
    refute Repo.exists?(from(m in Subs.Model.Match, where: m.source_event_id == ^root.id))

    refute Repo.get_by(EventHub.Model.Event,
             type: "subs_post_topic_restore_match",
             operation_ref: receipt.operation_ref
           )
  end

  @tag :controlled
  test "到达原截止后恢复不会登记话题首页", f do
    set_recovery_wait(1)
    {root, _pending, _registry} = topic_publication_fixture(f)
    post = Repo.get!(CMS.Model.Article, root.payload["target_ref"])
    assert {:ok, item} = CMS.Articles.trash(post, f.author, community: f.site)

    set_recovery_wait(120)

    remaining =
      root.payload["recovery_deadline"] * 1000 -
        DateTime.to_unix(DateTime.utc_now(), :millisecond)

    if remaining > 0, do: deadline_sleep(remaining)

    receipt = restore_topic_post(f, item)

    refute Repo.get_by(EventHub.Model.Event,
             type: "subs_post_topic_restore_page",
             operation_ref: receipt.operation_ref
           )

    refute Repo.exists?(from(m in Subs.Model.Match, where: m.source_event_id == ^root.id))
  end

  @tag :controlled
  test "原 P1 未登记话题路由，恢复后启用也不补排话题", f do
    set_recovery_wait(120)
    {root, _pending, _registry} = topic_publication_fixture(f, original_topics: false)
    refute Map.has_key?(root.expected_routes["listeners"], "controlled_topic_scan")
    post = Repo.get!(CMS.Model.Article, root.payload["target_ref"])

    Application.put_env(:groupher_server, :event_hub_live_topics, true)
    EventHub.Registry.install!()

    assert {:ok, item} = CMS.Articles.trash(post, f.author, community: f.site)
    receipt = restore_topic_post(f, item)
    assert topic_recovery_event(receipt, "subs_post_restored", "first")

    refute Repo.get_by(EventHub.Model.Event,
             type: "subs_post_topic_restore_page",
             operation_ref: receipt.operation_ref
           )
  end

  defp set_recovery_wait(seconds) do
    Application.put_env(:groupher_server, :post_subscription_recovery_seconds, seconds)
    EventHub.Registry.install!()
  end

  defp restore_topic_post(f, item) do
    command = Ecto.UUID.generate()

    for _ <- 1..2 do
      assert {:ok, _} =
               CMS.Articles.restore_trashed_receipt(item.hash_id, f.author,
                 command_id: command,
                 community_id: f.site.id,
                 thread: :post
               )
    end

    Repo.get_by!(CommandReceipt, command_id: command)
  end

  defp topic_recovery_event(receipt, type, suboperation) do
    Repo.get_by!(EventHub.Model.Event,
      type: type,
      operation_ref: receipt.operation_ref,
      suboperation_ref: suboperation
    )
  end

  defp run_exact(registry, event, status, key \\ :controlled_topic_scan) do
    assert {:ok, _} = EventHub.handoff(registry, event.id, %{})
    listener = Atom.to_string(key)

    row =
      Repo.get_by!(EventHub.Model.WorkItem, event_id: event.id, listener_key: listener)

    assert {:ok, claim} = EventHub.WorkItems.claim(row.id)
    assert {:ok, [%{status: ^status}]} = EventHub.Runner.run(registry, key, [claim])
  end

  defp topic_publication_fixture(f, opts \\ []) do
    # 普通场景保留挂起条件和每人两条命中，跨页场景显式扩大到每人 17 条。
    count = Keyword.get(opts, :conditions_per_recipient, 2)
    original_topics? = Keyword.get(opts, :original_topics, true)

    tag = %{"field" => "tag", "op" => "eq", "value" => "untracked-tag"}
    title = %{"field" => "title", "op" => "prefix", "value" => "x"}

    query = %{
      "version" => 1,
      "communities" => [f.site.ref],
      "sources" => [%{"resource" => "artiment", "filter" => %{"and" => [tag, title]}}]
    }

    first = %{action: :select, subscription_id: 0, revision: 0, condition_id: 0, query: query}

    assert {:ok, %{current: [pending]}} =
             Subs.update_topic(f.site, f.recipient, Ecto.UUID.generate(), first)

    for recipient <- [f.recipient, f.other] do
      initial =
        if recipient.id == f.recipient.id do
          Map.take(pending, [:subscription_id, :revision])
        else
          %{subscription_id: 0, revision: 0}
        end

      Enum.reduce(1..count, initial, fn number, parent ->
        filter = %{"field" => "title", "op" => "prefix", "value" => String.duplicate("x", number)}

        query = %{
          "version" => 1,
          "communities" => [f.site.ref],
          "sources" => [%{"resource" => "artiment", "filter" => filter}]
        }

        choice = Map.merge(parent, %{action: :select, condition_id: 0, query: query})

        assert {:ok, %{current: [row | _]}} =
                 Subs.update_topic(f.site, recipient, Ecto.UUID.generate(), choice)

        Map.take(row, [:subscription_id, :revision])
      end)
    end

    unless original_topics? do
      Application.put_env(:groupher_server, :event_hub_live_topics, false)
      EventHub.Registry.install!()
    end

    command = Ecto.UUID.generate()
    attrs = mock_attrs(:post, %{community_id: f.site.id, author: %{user: f.author}})
    attrs = Map.put(attrs, :title, String.duplicate("x", count) <> " topic")

    assert {:ok, _} =
             create_published_article(f.site, :post, attrs, f.author, command_id: command)

    receipt = Repo.get_by!(CommandReceipt, command_id: command)

    root =
      Repo.get_by!(EventHub.Model.Event,
        type: "post_first_visible",
        operation_ref: receipt.operation_ref
      )

    {:ok, registry} = EventHub.live_registry(:post_subscriptions)
    {root, pending, registry}
  end

  defp selection_event(root) do
    Repo.get_by!(EventHub.Model.Event,
      type: "subs_post_topic_selection",
      operation_ref: root.operation_ref,
      suboperation_ref: to_string(root.payload["scope_ref"])
    )
  end

  defp exercise(f, restore?, controlled?) do
    query = %{
      "version" => 1,
      "communities" => [f.site.ref],
      "sources" => [
        %{
          "resource" => "artiment",
          "filter" => %{"field" => "title", "op" => "prefix", "value" => "Topic"}
        }
      ]
    }

    request = %{action: :select, subscription_id: 0, revision: 0, condition_id: 0, query: query}

    assert {:ok, %{current: [rule]}} =
             Subs.update_topic(f.site, f.recipient, Ecto.UUID.generate(), request)

    command = Ecto.UUID.generate()
    attrs = mock_attrs(:post, %{community_id: f.site.id, author: %{user: f.author}})
    attrs = Map.put(attrs, :title, "Topic inbox evidence")

    assert {:ok, _} =
             create_published_article(f.site, :post, attrs, f.author, command_id: command)

    receipt = Repo.get_by!(CommandReceipt, command_id: command)

    root =
      Repo.get_by!(EventHub.Model.Event,
        type: "post_first_visible",
        operation_ref: receipt.operation_ref
      )

    {registry, match} =
      if controlled? do
        {:ok, registry} = EventHub.live_registry(:post_subscriptions)
        consume(registry, root, :controlled_topic_scan)
        selection = selection_event(root)
        consume(registry, selection, :controlled_topic_scan)
        consume(registry, selection, :controlled_topic_scan, 0)

        {registry,
         Repo.get_by!(Subs.Model.Match, source_event_id: root.id, condition_id: rule.condition_id)}
      else
        registry = TopicInbox.registry!()

        assert {:ok, %{claims: claims, next: nil}} =
                 EventHub.transact(fn ->
                   Subs.claim_topic_page_in_transaction(registry, root.id, 0)
                 end)

        {registry, Map.fetch!(claims, rule.condition_id)}
      end

    event =
      Repo.get_by!(EventHub.Model.Event,
        type: "subs_post_topic_matched",
        suboperation_ref: match.match_ref
      )

    assert {:ok, _} = EventHub.handoff(registry, event.id, %{})

    assert {:ok, [%{status: :completed}]} =
             EventHub.consume(registry, :isolated_topic_inbox, 0, 1)

    conn = simu_conn(:user, f.recipient)
    other = simu_conn(:user, f.other)
    args = %{pagi: %{cursor: %{first: 10}}}
    assert %{"mailbox" => %{"unreadTotalCount" => 1}} = gq_query(conn, @summary)
    assert %{"entries" => []} = gq_query(other, @list, args)

    assert %{"entries" => [%{"id" => display, "read" => false, "readRef" => reference}]} =
             gq_query(conn, @list, args)

    assert %{"affectedCount" => 1} = gq_mutation(conn, @mark, %{reference: reference})
    assert %{"mailbox" => %{"unreadTotalCount" => 0}} = gq_query(conn, @summary)

    if restore? do
      article = Repo.get!(CMS.Model.Article, match.target_ref)
      assert {:ok, item} = CMS.Articles.trash(article, f.author, community: f.site)
      assert %{"entries" => []} = gq_query(conn, @list, args)

      assert {:ok, _} =
               CMS.Articles.restore_trashed_receipt(item.hash_id, f.author,
                 command_id: Ecto.UUID.generate(),
                 community_id: f.site.id,
                 thread: :post
               )

      original = Repo.get!(CMS.Model.PostPublication, match.occurrence_ref)
      assert original.scope_ref == match.scope_ref and original.target_ref == match.target_ref
      assert is_nil(Repo.get!(CMS.Model.BindingInstance, match.scope_ref).closed_at)

      assert {:ok, :eligible} =
               EventHub.transact(fn -> Subs.verify_topic_in_transaction(registry, event.id) end)

      assert %{"entries" => [%{"id" => ^display, "read" => true}]} = gq_query(conn, @list, args)
    end

    cancel = %{
      action: :cancel,
      subscription_id: rule.subscription_id,
      revision: rule.revision,
      condition_id: rule.condition_id,
      query: nil
    }

    command = Ecto.UUID.generate()
    assert {:ok, %{current: []}} = Subs.update_topic(f.site, f.recipient, command, cancel)
    receipt = Repo.get_by!(CommandReceipt, command_id: command)

    changed =
      Repo.get_by!(EventHub.Model.Event,
        type: "subs_post_topic_choice_changed",
        operation_ref: receipt.operation_ref
      )

    if controlled? do
      consume(registry, changed, :controlled_topic_scan)

      item =
        Repo.get_by!(EventHub.Model.Event,
          type: "subs_post_topic_recheck_item",
          causation_id: changed.id
        )

      consume(registry, item, :controlled_topic_scan)
    else
      event_id = event.id

      assert {:ok, _} =
               EventHub.transact(fn ->
                 with {:ok, %{items: [%{event_id: ^event_id}], next: nil}} <-
                        Subs.topic_recheck_page_in_transaction(registry, changed.id, nil) do
                   TopicInbox.reconcile_in_transaction(registry, event_id)
                 end
               end)
    end

    assert %{"entries" => [%{"id" => ^display, "read" => true}]} = gq_query(conn, @list, args)

    if controlled? do
      Application.delete_env(:groupher_server, :event_hub_live_topics)
      EventHub.Registry.install!()
      refute Subs.Config.topics_enabled?()
      assert %{"entries" => [%{"id" => ^display, "read" => true}]} = gq_query(conn, @list, args)
    end
  end

  defp consume(registry, event, key, count \\ 1) do
    assert {:ok, _} = EventHub.handoff(registry, event.id, %{})
    assert {:ok, rows} = EventHub.consume(registry, key, 0, 1)
    assert length(rows) == count
    assert Enum.all?(rows, &(&1.status == :completed))
  end
end
