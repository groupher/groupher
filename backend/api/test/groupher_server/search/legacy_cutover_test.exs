defmodule GroupherServer.Search.LegacyCutoverTest do
  @moduledoc "只在本测试的隔离平台验证旧作业排空和迟到写入。"
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{CMS, EventHub, Repo, Search}
  alias CMS.SearchArtiments.Indexer
  alias CMS.Model.BindingInstance
  alias CMS.Outbox.{Event, InteractionDispatcher}
  alias CMS.Interactions.Model.ConsumerProgress
  alias CMS.Interactions.Consumers.Publications
  alias CMS.SearchArtiments.Model.{DeletionDelivery, DocumentKey}
  alias Search.Model.Document

  defmodule Platform do
    @moduledoc false
    alias GroupherServer.CMS
    @behaviour CMS.SearchArtiments.PlatformAdapter

    def child_spec(_) do
      %{
        id: __MODULE__,
        start:
          {Agent, :start_link,
           [fn -> %{sealed: false, writes: [], unknown: false} end, [name: __MODULE__]]}
      }
    end

    def mark_unknown, do: Agent.update(__MODULE__, &%{&1 | unknown: true})
    def unknown?, do: Agent.get(__MODULE__, & &1.unknown)

    def seal do
      Agent.get_and_update(__MODULE__, fn
        %{unknown: true} = state -> {{:error, :delivery_unknown}, state}
        state -> {{:ok, :sealed}, %{state | sealed: true}}
      end)
    end

    def writes, do: Agent.get(__MODULE__, & &1.writes)

    @impl true
    def upsert(rows, _opts), do: write(:upsert, Enum.map(rows, & &1.ref))
    @impl true
    def delete(refs), do: write(:delete, refs)
    @impl true
    def update_metrics(rows), do: write(:metrics, Enum.map(rows, &elem(&1, 0)))
    @impl true
    def search(_), do: {:error, :disabled}

    defp write(action, targets) do
      Agent.get_and_update(__MODULE__, fn
        %{sealed: true} = state -> {{:error, :legacy_write_closed}, state}
        %{unknown: true} = state -> {{:error, :delivery_unknown}, state}
        state -> {{:ok, :pass}, %{state | writes: [{action, targets} | state.writes]}}
      end)
    end
  end

  setup do
    start_supervised!(Platform)
    config = Application.fetch_env!(:groupher_server, :search_artiments)
    previous = Application.get_env(:groupher_server, :event_hub_live_scopes)

    Application.put_env(
      :groupher_server,
      :search_artiments,
      Keyword.put(config, :platform, Platform)
    )

    Application.put_env(:groupher_server, :event_hub_live_scopes, [])
    EventHub.install_registry!()

    on_exit(fn ->
      Application.put_env(:groupher_server, :search_artiments, config)

      if is_nil(previous) do
        Application.delete_env(:groupher_server, :event_hub_live_scopes)
      else
        Application.put_env(:groupher_server, :event_hub_live_scopes, previous)
      end

      EventHub.install_registry!()
    end)

    :ok
  end

  test "冻结旧写权前完成原范围工作，迟到作业拒绝，唯一投影交付" do
    {site, article, _, _} = mock_article(:post)
    root = Repo.get_by!(Event, resource_id: article.id, event: "article.published")

    assert {:ok, :pass} =
             CMS.Outbox.Workflow.Article.perform(%Oban.Job{
               args: %{"event_id" => root.id},
               attempt: 1,
               max_attempts: 3
             })

    old =
      Repo.all(
        from(e in Event, where: e.resource_id == ^article.id and e.event == "article.search_sync")
      )

    assert old != []
    assert {:error, :legacy_pending} = drained(article.id)

    for event <- old do
      job = %Oban.Job{args: %{"event_id" => event.id}, attempt: 1, max_attempts: 3}
      assert {:ok, :pass} = CMS.Outbox.Workflow.Article.perform(job)
    end

    assert {:ok, :pass} = drained(article.id)
    assert [{:upsert, [_]} | _] = Platform.writes()
    assert {:ok, :sealed} = Platform.seal()
    writes = Platform.writes()
    assert {:error, :legacy_write_closed} = Indexer.upsert_article(:post, article.id)
    assert {:error, :legacy_pending} = Indexer.sync_binding(:post, article.id, site.id)
    assert {:error, :legacy_write_closed} = Indexer.delete_article(:post, article.id)
    assert {:error, :legacy_write_closed} = CMS.SearchArtiments.update_metrics_confirmed([])
    assert {:error, :legacy_write_closed} = CMS.SearchArtiments.delete_confirmed([])
    assert writes == Platform.writes()
    assert %BindingInstance{id: scope} = Repo.get_by!(BindingInstance, article_id: article.id)

    Application.put_env(:groupher_server, :event_hub_live_scopes, [:search])
    registry = EventHub.install_registry!()
    source = Repo.get_by!(CMS.Model.ArticleEvent, article_id: article.id, type: :create)

    assert {:ok, [_]} =
             Repo.transact_result(fn ->
               CMS.SearchArtiments.SourceJoint.article(article, source.operation_ref, :create)
             end)

    event =
      Repo.one!(
        from(e in EventHub.Model.Event,
          where: e.type == "artiment_search_source" and e.payload["article_id"] == ^article.id
        )
      )

    assert {:ok, _} = EventHub.handoff(registry, event.id, %{})

    assert {:ok, [%{status: :completed}]} =
             EventHub.consume(registry, :artiment_search, 0, 1)

    assert %{state: :active, scope_ref: ^scope} = Repo.get_by!(Document, article_id: article.id)
    assert writes == Platform.writes()
  end

  test "周期重放重新打开已排空的统计交付，外部未决阻止封闭" do
    article = settled_metrics_fixture()
    keys = from(k in DocumentKey, where: k.resource_identity == ^article.id)

    {count, _} =
      Repo.update_all(keys,
        set: [updated_at: DateTime.add(DateTime.utc_now(:second), -301, :second)]
      )

    assert count > 0
    assert {:ok, n} = Publications.enqueue_due_reconciliations()
    assert n > 0
    assert {:error, :legacy_pending} = drained(article.id)
    assert {:ok, [_ | _]} = Publications.run(:search)
    assert {:ok, :pass} = drained(article.id)

    Platform.mark_unknown()
    assert {:error, :delivery_unknown} = Indexer.upsert_article(:post, article.id)
    assert {:error, :legacy_pending} = drained(article.id)
    assert {:error, :delivery_unknown} = Platform.seal()
    refute Repo.exists?(from(d in Document, where: d.article_id == ^article.id))
  end

  @tag timeout: 90_000
  test "冻结跨过真实定时轮询零再生，恢复后只交付一次并确认原键" do
    configure_algolia({self(), "published"})
    article = settled_metrics_fixture()
    due_article = settled_metrics_fixture()

    progress_query =
      from(p in ConsumerProgress, where: p.target_ref == ^article.id and p.consumer == "search")

    keys = from(k in DocumentKey, where: k.resource_identity == ^article.id)
    age = DateTime.add(DateTime.utc_now(:second), -301, :second)
    assert {count, _} = Repo.update_all(keys, set: [updated_at: age])
    assert count > 0

    before = Repo.one!(progress_query)
    reconcile_default()
    assert Repo.one!(progress_query).requested == before.requested + 1
    assert {:ok, [claim]} = CMS.Outbox.InteractionProgress.claim_search_target(article.id)
    assert claim.status == :claimed

    due_progress =
      Repo.get_by!(ConsumerProgress,
        consumer: "search",
        target_type: "article",
        target_ref: due_article.id,
        type: "upvote",
        emotion: "fixed",
        scope_ref: "stable"
      )

    assert due_progress.status == :pending
    assert due_progress.requested == due_progress.applied
    due_key = Repo.get_by!(DocumentKey, resource_identity: due_article.id)

    assert {1, _} =
             Repo.update_all(from(k in DocumentKey, where: k.id == ^due_key.id),
               set: [updated_at: age]
             )

    due_key = Repo.reload!(due_key)

    assert DateTime.compare(
             due_key.updated_at,
             DateTime.add(DateTime.utc_now(:second), -300, :second)
           ) != :gt

    target = %{provider: "algolia", account: "isolated", environment: "test", index: "isolated"}

    assert {:ok, %{task_namespace: namespace}} = Search.IndexOwnership.target(target)
    settle_fixture_tasks(namespace)

    assert {:ok, _} = Search.IndexOwnership.bind(target, Ecto.UUID.generate())
    previous = Application.get_env(:groupher_server, :search_writer_target)

    on_exit(fn ->
      if previous do
        Application.put_env(:groupher_server, :search_writer_target, previous)
      else
        Application.delete_env(:groupher_server, :search_writer_target)
      end
    end)

    Application.put_env(:groupher_server, :search_writer_target, Map.put(target, :generation, 1))
    Application.put_env(:groupher_server, :event_hub_live_scopes, [:search])
    EventHub.install_registry!()
    assert {:ok, _} = Search.IndexOwnership.freeze(target, 1, Ecto.UUID.generate())
    assert {:ok, %{pending: %{progress: true}}} = Search.IndexOwnership.drain_status()

    assert {:error, :legacy_pending} =
             Search.IndexOwnership.take_over(target, 1, Ecto.UUID.generate())

    assert_receive {:submitted, [_ | _]}
    assert_receive {:poll, _}
    flush_platform_messages()

    assert {:ok, _} = EventHub.live_registry(:search)
    short_cycle = %InteractionDispatcher{search_reconcile_ms: 100}
    short_cycle_started = System.monotonic_time(:millisecond)

    assert {:noreply, short_cycle} =
             InteractionDispatcher.handle_info(:search_reconcile, short_cycle)

    assert is_reference(short_cycle.search_reconcile_timer)
    assert Repo.reload!(due_progress) == due_progress
    assert Repo.reload!(due_key) == due_key

    Application.put_env(:groupher_server, :event_hub_live_scopes, [])
    EventHub.install_registry!()
    assert {:error, :event_hub_disabled} = EventHub.live_registry(:search)

    # 只有本次短周期计时器仍有效，唤醒后必须依赖停流写权守卫。
    assert {:error, :legacy_frozen} = Indexer.upsert_article(:post, article.id)
    assert_receive :search_reconcile, 2_000
    assert System.monotonic_time(:millisecond) - short_cycle_started >= 99
    assert Process.read_timer(short_cycle.search_reconcile_timer) == false
    reconcile_default()
    assert Repo.one!(progress_query) == claim
    assert Repo.reload!(due_progress) == due_progress
    assert Repo.reload!(due_key) == due_key
    refute_received {:submitted, _}
    before_keys = Repo.all(keys)

    assert {:ok, %{generation: 2}} =
             Search.IndexOwnership.resume_legacy(target, 1, Ecto.UUID.generate())

    assert Repo.one!(progress_query) == claim
    Application.put_env(:groupher_server, :search_writer_target, Map.put(target, :generation, 2))
    assert {:error, :event_hub_disabled} = EventHub.live_registry(:search)

    reconcile_default()
    regenerated = Repo.reload!(due_progress)
    assert regenerated.status == :pending
    assert regenerated.requested == due_progress.requested + 1
    assert regenerated.applied == due_progress.applied
    assert Repo.reload!(due_key) == due_key
    assert Repo.one!(progress_query) == claim

    # Expire only this fixture's lease independently of timer delivery rounding.
    assert {1, _} = Repo.update_all(progress_query, set: [lease_until: age])
    assert {:ok, _} = CMS.Outbox.InteractionProgress.recover("search")
    assert {:error, :stale_interaction_progress} = CMS.Outbox.InteractionProgress.lock(claim)
    assert {:ok, [:delivered]} = Publications.run_search_target(article.id)
    assert_receive {:accepted, task_ref}

    assert %{generation: 2, state: :confirmed, action: :metrics} =
             Repo.get_by!(Search.Model.ExternalAttempt,
               task_namespace: namespace,
               task_ref: task_ref
             )

    assert_receive {:submitted, refs}
    assert Enum.sort(refs) == Enum.sort(Enum.map(before_keys, & &1.document_key))
    assert_receive {:poll, _}
    assert {:ok, []} = Publications.run_search_target(article.id)
    refute_received {:submitted, _}

    progress = Repo.one!(progress_query)
    assert progress.id == claim.id
    assert progress.requested == claim.requested
    assert progress.applied == claim.requested

    assert Repo.all(keys) |> Enum.map(& &1.id) |> Enum.sort() ==
             before_keys |> Enum.map(& &1.id) |> Enum.sort()

    for key <- before_keys do
      revision = key.latest_document_revision + 1

      assert %{latest_document_revision: ^revision, confirmed_revision: ^revision} =
               Repo.get!(DocumentKey, key.id)
    end
  end

  test "生产初始化与后续补扫都保持真实 30 秒计时器" do
    previous_repo = Repo.get_dynamic_repo()

    try do
      assert {:ok, %InteractionDispatcher{} = state} = InteractionDispatcher.init(nil)
      assert state.empty_delay == 200
      assert_default_timer(state)
      assert_received :dispatch
      assert_received :ticket_recover
    after
      Repo.put_dynamic_repo(previous_repo)
    end

    reconcile_default()
  end

  defp reconcile_default do
    assert {:noreply, state} =
             InteractionDispatcher.handle_info(:search_reconcile, %InteractionDispatcher{})

    assert_default_timer(state)
  end

  defp assert_default_timer(state) do
    assert state.search_reconcile_ms == 30_000
    assert Process.read_timer(state.search_reconcile_timer) in 29_000..30_000
    assert Process.cancel_timer(state.search_reconcile_timer) in 1..30_000
    refute_received :search_reconcile
  end

  defp settled_metrics_fixture do
    {_, article, _, owner} = mock_article(:post)
    root = Repo.get_by!(Event, resource_id: article.id, event: "article.published")
    assert {:ok, :pass} = perform(root)

    for event <-
          Repo.all(
            from(e in Event,
              where: e.resource_id == ^article.id and e.event == "article.search_sync"
            )
          ) do
      assert {:ok, :pass} = perform(event)
    end

    assert {:ok, _} = CMS.Interactions.upvote(article, owner, Ecto.UUID.generate())
    GroupherServer.Test.PostUpvoteFixture.project!(article)
    assert {:ok, [:delivered]} = Publications.run_search_target(article.id)
    assert {:ok, :pass} = drained(article.id)
    article
  end

  defmodule Transport do
    @moduledoc false
    @behaviour Tesla.Adapter

    @impl true
    def call(%Tesla.Env{method: :post, body: body} = env, owner) do
      {owner, task} =
        case owner do
          {pid, _status} ->
            task = System.unique_integer([:positive])
            send(pid, {:accepted, Integer.to_string(task)})
            {pid, task}

          pid ->
            {pid, 71}
        end

      requests = Jason.decode!(body)["requests"]
      ids = Enum.map(requests, & &1["body"]["objectID"])
      send(owner, {:submitted, ids})
      mock_reply(env, %{"taskID" => task, "objectIDs" => ids})
    end

    def call(%Tesla.Env{method: :get} = env, {owner, status}) do
      send(owner, {:poll, env.url})
      mock_reply(env, %{"status" => status})
    end

    def call(%Tesla.Env{method: :get} = env, owner), do: call(env, {owner, "notPublished"})

    defp mock_reply(env, body) do
      {:ok,
       %{
         env
         | status: 200,
           body: Jason.encode!(body),
           headers: [{"content-type", "application/json"}]
       }}
    end
  end

  test "真实平台协议已受理但任务未完成，确认和接管都保持封闭" do
    {_, article, _, owner} = mock_article(:post)
    root = Repo.get_by!(Event, resource_id: article.id, event: "article.published")
    assert {:ok, :pass} = perform(root)

    for event <-
          Repo.all(
            from(e in Event,
              where: e.resource_id == ^article.id and e.event == "article.search_sync"
            )
          ) do
      assert {:ok, :pass} = perform(event)
    end

    assert {:ok, _} = CMS.Interactions.upvote(article, owner, Ecto.UUID.generate())
    GroupherServer.Test.PostUpvoteFixture.project!(article)
    configure_algolia(self())

    fixture = Repo.get_by!(ConsumerProgress, consumer: "search", target_ref: article.id)
    assert fixture.requested > fixture.applied
    assert {:ok, [{:ok, :pending}]} = Publications.run_search_target(article.id)
    assert_receive {:submitted, [_]}
    assert_receive {:poll, url}
    assert String.ends_with?(url, "/task/71")

    target = %{provider: "algolia", account: "isolated", environment: "test", index: "isolated"}
    assert {:ok, %{task_namespace: namespace}} = Search.IndexOwnership.target(target)

    assert %{state: :submitted, index_name: "legacy", generation: 1} =
             Repo.get_by!(Search.Model.ExternalAttempt, task_namespace: namespace, task_ref: "71")

    assert {:error, :legacy_pending} = Search.IndexOwnership.bind(target, Ecto.UUID.generate())

    assert %{requested: requested, applied: applied, failure_generation: 1} =
             Repo.get!(ConsumerProgress, fixture.id)

    assert requested > applied
    assert requested == fixture.requested and applied == fixture.applied

    assert %{confirmed_revision: 0, latest_document_revision: 1} =
             Repo.get_by!(DocumentKey, resource_identity: article.id)

    assert {:error, :legacy_pending} = drained(article.id)
    refute Repo.exists?(from(d in Document, where: d.article_id == ^article.id))
  end

  defp configure_algolia(transport_arg) do
    original = Application.fetch_env!(:tesla, :adapter)
    Application.put_env(:tesla, :adapter, {Transport, transport_arg})
    on_exit(fn -> Application.put_env(:tesla, :adapter, original) end)
    assert {Transport, :call, [pid]} = Tesla.effective_adapter(Tesla)
    assert pid == transport_arg
    config = Application.fetch_env!(:groupher_server, :search_artiments)
    algolia = [application_id: "isolated", admin_api_key: "isolated", index_name: "isolated"]

    Application.put_env(
      :groupher_server,
      :search_artiments,
      Keyword.merge(config, platform: CMS.SearchArtiments.Algolia, algolia: algolia)
    )
  end

  defp settle_fixture_tasks(namespace) do
    receive do
      {:accepted, ref} ->
        attempt =
          Repo.get_by!(Search.Model.ExternalAttempt, task_namespace: namespace, task_ref: ref)

        if attempt.state == :submitted do
          assert {:ok, :pass} = CMS.SearchArtiments.Algolia.reconcile_task(attempt)
        end

        settle_fixture_tasks(namespace)
    after
      0 -> :ok
    end
  end

  defp flush_platform_messages do
    receive do
      {:submitted, _} -> flush_platform_messages()
      {:poll, _} -> flush_platform_messages()
    after
      0 -> :ok
    end
  end

  defp perform(event) do
    CMS.Outbox.Workflow.Article.perform(%Oban.Job{
      args: %{"event_id" => event.id},
      attempt: 1,
      max_attempts: 3
    })
  end

  defp drained(id) do
    outbox =
      from(e in Event,
        where:
          e.resource_id == ^id and
            e.event in [
              "article.search_sync",
              "article.published",
              "article.updated",
              "article.visibility_changed",
              "article.review_changed"
            ] and e.status != :done
      )

    progress =
      from(p in ConsumerProgress,
        where:
          p.consumer == "search" and p.target_ref == ^id and
            (p.status in [:failed, :claimed] or p.applied < p.requested)
      )

    deletions =
      from(d in DeletionDelivery, where: d.resource_identity == ^id and d.state != :confirmed)

    jobs =
      from(j in Oban.Job,
        where:
          j.worker == "GroupherServer.Jobs.SearchIndex" and j.args["ref"] == ^id and
            j.state not in ["completed", "cancelled"]
      )

    if Platform.unknown?() or Enum.any?([outbox, progress, deletions, jobs], &Repo.exists?/1) do
      {:error, :legacy_pending}
    else
      {:ok, :pass}
    end
  end
end
