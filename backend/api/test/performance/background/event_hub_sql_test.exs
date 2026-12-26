Code.require_file("../support/sql_case.exs", __DIR__)

defmodule GroupherServer.Performance.EventHubSqlTest do
  @moduledoc """
  独立库对照普通 Outbox、互动专用路径和通用 EventHub 夹具。

      事实登记 -> 交接 -> 工作与目标进度 -> SQL 指纹
  """

  use GroupherServer.TestMate, async: false

  alias GroupherServer.{EventHub, Jobs, Performance}
  alias CMS.Interactions.Model.{ConsumerProgress, ConsumerTodo, InteractionEvent}
  alias CMS.Outbox
  alias CMS.Outbox.{Dispatcher, InteractionDispatcher, InteractionProgress, InteractionQueue}
  alias EventHub.{Model, Progress, Registry, WorkItems}
  alias Performance.{SqlCapture, SqlCase}

  @moduletag :performance
  @moduletag skip: System.get_env("EVENT_HUB_SQL") != "1"

  defmodule Facts do
    use GroupherServer.EventHub

    event(:updated,
      required: [:article, :binding, :revision, :community, :community_id, :inner_id, :thread],
      identity: [:article, :binding, :revision],
      compare: [:community, :community_id, :inner_id, :thread],
      validator: :article?
    )

    event(:reacted,
      required: [:article, :binding, :fact, :action, :emotion, :actor, :author, :community_id],
      identity: [:fact, :action, :binding],
      compare: [:article, :actor, :author, :community_id, :emotion],
      validator: :interaction?,
      require_suboperation: true
    )

    def article?(data) do
      is_binary(data.article) and is_binary(data.revision) and is_integer(data.binding) and
        is_binary(data.community) and is_integer(data.community_id) and
        is_integer(data.inner_id) and data.thread == "post"
    end

    def interaction?(data) do
      is_binary(data.article) and is_integer(data.binding) and is_binary(data.fact) and
        data.action == "add" and data.emotion == "fixed" and is_integer(data.actor) and
        is_integer(data.author) and is_integer(data.community_id)
    end
  end

  defmodule ArticleEffect do
    use GroupherServer.EventHub, key: :article
    listen([:updated])
    def handle(_, _), do: {:ok, :completed}
  end

  for {module, key} <- [
        {Analysis, :analysis},
        {Ticket, :ticket},
        {Stats, :stats},
        {Achievement, :achievement},
        {Notification, :notification}
      ] do
    defmodule Module.concat(__MODULE__, module) do
      use GroupherServer.EventHub, key: key
      listen([:reacted])
      def handle(_, _), do: {:ok, :completed}
    end
  end

  for {module, key, scope} <- [
        {StatsTarget, :stats_target, "stable"},
        {Preview, :preview, "stable"},
        {PreviewCache, :preview_cache, "preview"}
      ] do
    defmodule Module.concat(__MODULE__, module) do
      use GroupherServer.EventHub, key: key
      listen([:reacted])

      @scope scope
      def merge_key(event) do
        {:article, [event.payload.article, "upvote", event.payload.emotion, @scope]}
      end

      def handle_batch(_), do: {:ok, []}
    end
  end

  @exact [
    __MODULE__.Analysis,
    __MODULE__.Ticket,
    __MODULE__.Stats,
    __MODULE__.Achievement,
    __MODULE__.Notification
  ]
  @targets [__MODULE__.StatsTarget, __MODULE__.Preview, __MODULE__.PreviewCache]

  setup do
    target = Application.fetch_env!(:groupher_server, :managed_database_target)
    config = Repo.config()
    assert config[:database] == target[:database]
    assert config[:hostname] == "127.0.0.1"
    assert String.ends_with?(config[:database], "_test")
    assert System.fetch_env!("SCENARIO_SQL_REPORT") != ""
    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})
    :ok
  end

  test "普通文章更新的首写、重放与单事件交接" do
    article = Ecto.UUID.generate()
    revision = Ecto.UUID.generate()
    operation = Ecto.UUID.generate()

    data = %{
      community: "fixture",
      community_id: 2,
      thread: "post",
      inner_id: 1,
      article_id: article,
      snapshot_id: revision
    }

    attrs = %{
      event: "article.updated",
      worker: Jobs.CMSOutboxArticle,
      operation_ref: operation,
      resource_type: "article",
      resource_id: article,
      dedupe_key: Outbox.DedupeKey.encode([2, 1, operation, revision]),
      data: data,
      defer_wakeup: true
    }

    write = fn -> Repo.transact_result(fn -> Outbox.send(attrs) end) end
    first = capture("ordinary", "cms", "first", 1, write)
    assert capture("ordinary", "cms", "replay", 1, write).id == first.id
    assert first.wakeup_pending
    assert 1 == capture("ordinary", "cms", "handoff", 1, &Dispatcher.dispatch/0)

    assert Repo.aggregate(from(j in Oban.Job, where: j.args["event_id"] == ^first.id), :count) ==
             1

    refute Repo.get!(Outbox.Event, first.id).wakeup_pending

    registry = registry([ArticleEffect], :reacted)

    meta = %EventHub.Meta{
      operation_ref: Ecto.UUID.generate(),
      occurred_at: DateTime.utc_now(:second)
    }

    payload = %{
      article: Ecto.UUID.generate(),
      binding: 1,
      revision: Ecto.UUID.generate(),
      community: data.community,
      community_id: data.community_id,
      inner_id: data.inner_id,
      thread: data.thread
    }

    emit = fn ->
      Repo.transact_result(fn -> EventHub.persist(registry, :updated, 1, payload, meta) end)
    end

    event = capture("ordinary", "hub", "first", 1, emit)
    assert capture("ordinary", "hub", "replay", 1, emit).id == event.id

    assert %{"listeners" => %{"article" => %{"items" => ["main"]}}} =
             capture("ordinary", "hub", "handoff", 1, fn ->
               EventHub.handoff(registry, event.id, %{})
             end)

    assert Repo.aggregate(from(w in Model.WorkItem, where: w.event_id == ^event.id), :count) == 1
    assert Repo.get!(Model.Event, event.id).dispatch_status == :dispatched
    record_sizes("ordinary", event.id)
  end

  test "互动 Post 点赞分列命令、交接、目标合并与领取确认" do
    {_, post, _, _} = mock_article(:post)
    {:ok, actor} = db_insert(:user)
    command = Ecto.UUID.generate()
    mutate = fn -> CMS.Interactions.upvote(post, actor, command) end
    capture("interaction", "cms", "command", 1, mutate)
    capture("interaction", "cms", "receipt_replay", 1, mutate)
    receipt = Repo.get_by!(CMS.Model.CommandReceipt, command_id: command)
    event = Repo.get_by!(InteractionEvent, operation_ref: receipt.operation_ref)
    assert event.wakeup_pending
    assert 1 == capture("interaction", "cms", "handoff", 1, &InteractionDispatcher.dispatch/0)
    refute Repo.get!(InteractionEvent, event.id).wakeup_pending
    todos = from(w in ConsumerTodo, where: w.event_id == ^event.id)
    assert Repo.aggregate(todos, :count) == 5

    assert Repo.aggregate(from(p in ConsumerProgress, where: p.target_ref == ^post.id), :count) ==
             3

    [todo] =
      capture("interaction", "cms", "claim_item", 1, fn ->
        InteractionQueue.claim("analysis", 1)
      end)

    assert todo.event_id == event.id

    capture("interaction", "cms", "confirm_item", 1, fn ->
      Repo.transact_result(fn ->
        with {:ok, current} <- InteractionQueue.lock(todo) do
          InteractionQueue.confirm(current)
        end
      end)
    end)

    [target] =
      capture("interaction", "cms", "claim_target", 1, fn ->
        InteractionProgress.claim("preview", 1)
      end)

    assert target.target_ref == post.id

    capture("interaction", "cms", "confirm_target", 1, fn ->
      Repo.transact_result(fn ->
        with {:ok, current} <- InteractionProgress.lock(target) do
          InteractionProgress.confirm(current, target.requested)
        end
      end)
    end)

    registry = registry(@exact ++ @targets, :updated)
    article = Ecto.UUID.generate()
    fact = "article_upvote/#{System.unique_integer([:positive])}"

    meta = %EventHub.Meta{
      operation_ref: Ecto.UUID.generate(),
      suboperation_ref: "article/#{article}/upvote/fixed/add/#{fact}",
      occurred_at: event.occurred_at
    }

    payload = %{
      article: article,
      binding: event.binding_ref,
      fact: fact,
      action: "add",
      emotion: event.emotion,
      actor: event.identity_ref,
      author: event.author_user_ref,
      community_id: event.community_ref
    }

    emit = fn ->
      Repo.transact_result(fn -> EventHub.persist(registry, :reacted, 1, payload, meta) end)
    end

    hub = capture("interaction", "hub", "fact_only", 1, emit)
    assert capture("interaction", "hub", "fact_replay", 1, emit).id == hub.id

    evidence =
      capture("interaction", "hub", "handoff", 1, fn ->
        EventHub.handoff(registry, hub.id, %{})
      end)

    assert map_size(evidence["listeners"]) == 8
    items = from(w in Model.WorkItem, where: w.event_id == ^hub.id)
    assert Repo.aggregate(items, :count) == 5
    record_sizes("interaction", hub.id)

    work = Repo.one!(from(w in items, where: w.listener_key == "analysis"))
    claimed = capture("interaction", "hub", "claim_item", 1, fn -> WorkItems.claim(work.id) end)

    capture("interaction", "hub", "confirm_item", 1, fn ->
      WorkItems.confirm(work.id, claimed.claim_generation)
    end)

    key = evidence["listeners"]["preview"]["target"]
    target = Repo.get_by!(Model.Progress, listener_key: "preview", target_key: key)

    claimed =
      capture("interaction", "hub", "claim_target", 1, fn -> Progress.claim(target.id) end)

    capture("interaction", "hub", "confirm_target", 1, fn ->
      Progress.confirm(target.id, claimed.claim_generation, claimed.captured_requested)
    end)

    assert Repo.get!(Model.Progress, target.id).applied == 1
    assert Repo.get!(Model.WorkItem, work.id).status == :completed
  end

  @tag :queue_plan
  test "通用待办与过期租约候选扫描的索引计划" do
    contract = registry(@exact ++ @targets, :updated)

    for index <- 1..100 do
      event = %{
        article_ref: Ecto.UUID.generate(),
        author_user_ref: 1,
        binding_ref: index,
        community_ref: 2,
        emotion: "fixed",
        fact_ref: "article_upvote/#{index}",
        identity_ref: index,
        occurred_at: DateTime.utc_now(:second),
        operation_ref: Ecto.UUID.generate(),
        suboperation_ref: "upvote/#{index}"
      }

      id = interaction_fixture(contract, event)
      assert {:ok, _} = EventHub.handoff(contract, id, %{})
    end

    items = from(w in Model.WorkItem, where: w.listener_key == "analysis" and w.partition == 0)

    targets =
      from(p in Model.Progress, where: p.listener_key == "preview" and p.requested > p.applied)

    pending_items =
      from(w in items,
        where: w.status == :pending and w.available_at <= fragment("statement_timestamp()"),
        order_by: [w.available_at, w.id],
        limit: 25,
        select: w.id,
        lock: "FOR UPDATE SKIP LOCKED"
      )

    pending_targets =
      from(p in targets,
        where: p.status == :pending and p.available_at <= fragment("statement_timestamp()"),
        order_by: [p.oldest_pending_at, p.id],
        limit: 25,
        select: p.id,
        lock: "FOR UPDATE SKIP LOCKED"
      )

    expired_ids =
      for {name, query, module} <- [
            {"items", pending_items, WorkItems},
            {"targets", pending_targets, Progress}
          ] do
        candidate_plan("candidate/" <> name, query)
        ids = Repo.all(query)
        assert length(ids) == 25

        selected = Enum.take(ids, 5)

        for id <- selected do
          {:ok, claim} = module.claim(id)

          Repo.update!(
            Ecto.Changeset.change(claim, lease_until: DateTime.add(DateTime.utc_now(:second), -1))
          )
        end

        {name, selected}
      end

    expired_ids = Map.new(expired_ids)

    for {name, query} <- [{"items", items}, {"targets", targets}] do
      selected = Map.fetch!(expired_ids, name)

      expired =
        from(w in query,
          where:
            w.id in ^selected and w.status == :claimed and
              w.lease_until <= fragment("statement_timestamp()"),
          order_by: [w.lease_until, w.id],
          limit: 25,
          select: w.id,
          lock: "FOR UPDATE SKIP LOCKED"
        )

      candidate_plan("candidate/expired-" <> name, expired)
      assert Enum.sort(Repo.all(expired)) == Enum.sort(selected)
    end
  end

  test "无关进度不影响本轮交接对账" do
    contract = registry(@exact ++ @targets, :updated)
    article = Ecto.UUID.generate()

    ids =
      for revision <- 1..2 do
        interaction_fixture(contract, %{
          article_ref: article,
          binding_ref: 1,
          community_ref: 2,
          author_user_ref: 1,
          identity_ref: revision,
          emotion: "fixed",
          fact_ref: "article_upvote/#{revision}",
          occurred_at: DateTime.utc_now(:second),
          operation_ref: Ecto.UUID.generate(),
          suboperation_ref: "upvote/#{revision}"
        })
      end

    other = Ecto.UUID.generate()
    assert {:ok, _} = Progress.request("preview", other, DateTime.utc_now(:second))
    receipts = dispatch_fixture("progress-scope", contract, ids, 5)
    assert_progress(receipts, 1)
    assert Repo.get_by!(Model.Progress, listener_key: "preview", target_key: other).requested == 1
  end

  for size <- [10, 100], shape <- [:hot, :cold, :mixed] do
    @tag :batch
    test "普通与互动 #{size} 项 #{shape} 目标" do
      size = unquote(size)
      shape = unquote(shape)
      targets = target_keys(shape, size)

      ordinary = "ordinary-#{shape}-#{size}"
      interaction = "interaction-#{shape}-#{size}"
      articles = Map.new(targets, &{&1, Ecto.UUID.generate()})
      source = for target <- targets, do: {articles[target], Ecto.UUID.generate()}
      contract = registry([ArticleEffect], :reacted)

      cms =
        capture(ordinary, "cms", "first", size, fn ->
          {:ok, Enum.map(source, &ordinary_event/1)}
        end)

      hub =
        capture(ordinary, "hub", "first", size, fn ->
          {:ok, Enum.map(source, &ordinary_fixture(contract, &1))}
        end)

      assert size == capture(ordinary, "cms", "handoff", size, &Dispatcher.dispatch/0)

      assert Repo.aggregate(
               from(e in Outbox.Event, where: e.id in ^cms and not e.wakeup_pending),
               :count
             ) == size

      dispatch_fixture(ordinary, contract, hub, 1)

      {community, post, _, author} = mock_article(:post)

      posts =
        Map.new(Enum.uniq(targets), fn
          0 ->
            {0, post}

          key ->
            {_, article, _, _} = mock_article(:post, community, author)
            {key, article}
        end)

      commands =
        for key <- targets do
          {:ok, actor} = db_insert(:user)
          {posts[key], actor, Ecto.UUID.generate()}
        end

      capture(interaction, "cms", "command", size, fn ->
        for {article, actor, command} <- commands do
          assert {:ok, _} = CMS.Interactions.upvote(article, actor, command)
        end

        {:ok, size}
      end)

      post_ids = Enum.map(posts, fn {_, article} -> article.id end)

      events =
        Repo.all(
          from(e in InteractionEvent, where: e.article_ref in ^post_ids and e.type == :upvote)
        )

      assert length(events) == size
      contract = registry(@exact ++ @targets, :updated)

      hub =
        capture(interaction, "hub", "fact_only", size, fn ->
          {:ok, Enum.map(events, &interaction_fixture(contract, &1))}
        end)

      assert size ==
               capture(interaction, "cms", "handoff", size, &InteractionDispatcher.dispatch/0)

      ids = Enum.map(events, & &1.id)

      assert Repo.aggregate(from(w in ConsumerTodo, where: w.event_id in ^ids), :count) ==
               size * 5

      current_targets = from(p in ConsumerProgress, where: p.target_ref in ^post_ids)
      assert Repo.aggregate(current_targets, :count) == length(post_ids) * 3
      receipts = dispatch_fixture(interaction, contract, hub, 5)
      assert_progress(receipts, length(post_ids))
    end
  end

  defp target_keys(:hot, size), do: List.duplicate(0, size)
  defp target_keys(:cold, size), do: Enum.to_list(1..size)

  defp target_keys(:mixed, size) do
    List.duplicate(0, div(size * 8, 10)) ++ Enum.to_list(1..div(size, 5))
  end

  defp ordinary_event({id, revision}) do
    operation = Ecto.UUID.generate()

    attrs = %{
      event: "article.updated",
      worker: Jobs.CMSOutboxArticle,
      operation_ref: operation,
      resource_type: "article",
      resource_id: id,
      dedupe_key: Outbox.DedupeKey.encode([2, 1, operation, revision]),
      data: %{
        community: "fixture",
        community_id: 2,
        thread: "post",
        inner_id: 1,
        article_id: id,
        snapshot_id: revision
      },
      defer_wakeup: true
    }

    {:ok, event} = Repo.transact_result(fn -> Outbox.send(attrs) end)
    event.id
  end

  defp ordinary_fixture(contract, {id, revision}) do
    payload = %{
      article: id,
      binding: 1,
      revision: revision,
      community: "fixture",
      community_id: 2,
      thread: "post",
      inner_id: 1
    }

    meta = %EventHub.Meta{
      operation_ref: Ecto.UUID.generate(),
      occurred_at: DateTime.utc_now(:second)
    }

    {:ok, event} =
      Repo.transact_result(fn -> EventHub.persist(contract, :updated, 1, payload, meta) end)

    event.id
  end

  defp interaction_fixture(contract, event) do
    meta = %EventHub.Meta{
      operation_ref: event.operation_ref,
      suboperation_ref: event.suboperation_ref,
      occurred_at: event.occurred_at
    }

    payload = %{
      article: event.article_ref,
      binding: event.binding_ref,
      fact: event.fact_ref,
      action: "add",
      emotion: event.emotion,
      actor: event.identity_ref,
      author: event.author_user_ref,
      community_id: event.community_ref
    }

    {:ok, result} =
      Repo.transact_result(fn -> EventHub.persist(contract, :reacted, 1, payload, meta) end)

    result.id
  end

  defp dispatch_fixture(scenario, contract, ids, per_event) do
    size = length(ids)
    due = capture(scenario, "hub", "scan", size, fn -> EventHub.Handoff.due(size) end)
    assert Enum.sort(due) == Enum.sort(ids)

    receipts =
      capture(scenario, "hub", "handoff", size, fn ->
        receipts =
          for id <- due do
            assert {:ok, evidence} = EventHub.handoff(contract, id, %{})
            evidence
          end

        {:ok, receipts}
      end)

    assert Repo.aggregate(from(w in Model.WorkItem, where: w.event_id in ^ids), :count) ==
             per_event * size

    assert Repo.aggregate(
             from(e in Model.Event, where: e.id in ^ids and e.dispatch_status == :dispatched),
             :count
           ) == size

    receipts
  end

  defp assert_progress(receipts, target_count) do
    requests =
      for receipt <- receipts,
          {listener, %{"target" => target, "requested" => generation}} <- receipt["listeners"] do
        {{listener, target}, generation}
      end

    assert length(requests) == length(receipts) * 3
    grouped = Enum.group_by(requests, &elem(&1, 0), &elem(&1, 1))
    assert map_size(grouped) == target_count * 3

    expected =
      Map.new(grouped, fn {identity, generations} ->
        count = length(generations)
        assert Enum.sort(generations) == Enum.to_list(1..count)
        {identity, count}
      end)

    identities =
      for {listener, target} <- Map.keys(expected) do
        %{listener_key: listener, target_key: target}
      end

    query =
      from(p in Model.Progress,
        join: v in values(identities, %{listener_key: :string, target_key: :string}),
        on: p.listener_key == v.listener_key and p.target_key == v.target_key,
        select: {{p.listener_key, p.target_key}, p.requested}
      )

    assert Map.new(Repo.all(query)) == expected
  end

  defp registry(listeners, unused) do
    execution = Enum.map(listeners, &{&1.__event_hub__().listener.key, :runner})

    Registry.assemble!([Facts | listeners], execution, [{unused, "fixture"}], [], %{
      instance: "test",
      build: "event-hub-sql"
    })
  end

  defp candidate_plan(key, query) do
    [%{"Plan" => root}] =
      Repo.explain(:all, query, analyze: true, buffers: true, format: :map, mode: :savepoint)

    report = %{key: key, plan: plan_nodes(root)}

    File.write!(
      System.fetch_env!("SCENARIO_SQL_REPORT") <> ".plans",
      Jason.encode!(report) <> "\n",
      [:append]
    )
  end

  defp plan_nodes(root) do
    fields = [
      "Node Type",
      "Index Name",
      "Relation Name",
      "Actual Rows",
      "Actual Loops",
      "Rows Removed by Filter",
      "Shared Hit Blocks",
      "Shared Read Blocks",
      "Shared Dirtied Blocks",
      "WAL Bytes",
      "WAL Records",
      "WAL FPI",
      "Tuples Inserted",
      "Conflicting Tuples"
    ]

    [Map.take(root, fields) | Enum.flat_map(root["Plans"] || [], &plan_nodes/1)]
  end

  defp capture(scenario, path, phase, size, run) do
    key = "event-hub." <> scenario <> "/" <> path <> "-" <> phase

    {{:ok, result}, sample} = SqlCapture.capture(Ecto.UUID.generate(), key, run)

    SqlCase.publish(key, sample, %{
      path: path,
      phase: phase,
      size: size,
      scope: "isolated_fixture"
    })

    result
  end

  # 对账在采样窗口外。字段大小与整行字节分列，不用作 WAL 或索引写入量。
  defp record_sizes(scenario, event_id) do
    sizes =
      Repo.one!(
        from(e in Model.Event,
          where: e.id == ^event_id,
          select: %{
            expectedRoutes: fragment("pg_column_size(?)", e.expected_routes),
            handoff: fragment("pg_column_size(?)", e.handoff),
            payload: fragment("pg_column_size(?)", e.payload)
          }
        )
      )

    File.write!(
      System.fetch_env!("SCENARIO_SQL_REPORT") <> ".sizes",
      Jason.encode!(%{case: scenario, sizes: sizes}) <> "\n",
      [:append]
    )
  end
end
