defmodule GroupherServer.Test.CMS.Press.InvalidationTest do
  @moduledoc false

  use GroupherServer.TestMate, async: false

  alias GroupherServer.CMS
  alias CMS.Model.{ArticlePublic, CommandReceipt}
  alias CMS.Outbox.Event
  alias CMS.Press.Invalidation

  defmodule Endpoint do
    @moduledoc false

    import Plug.Conn

    def init(opts), do: opts

    def call(conn, _opts) do
      status = Application.fetch_env!(:groupher_server, :press_invalidation_test_status)

      if pid = Application.get_env(:groupher_server, :press_invalidation_test_pid) do
        send(pid, {:press_invalidation_received, conn.request_path})
      end

      conn
      |> put_resp_content_type("application/json")
      |> send_resp(status, ~s({"ok":true}))
    end
  end

  defmodule UnavailableSearch do
    @moduledoc false
    @behaviour CMS.SearchArtiments.PlatformAdapter
    def upsert(_articles, _opts), do: {:error, :search_unavailable}
    def delete(_refs), do: {:error, :search_unavailable}
    def update_metrics(_updates), do: {:error, :search_unavailable}
    def search(_query), do: {:error, :search_unavailable}
  end

  setup do
    search = Application.fetch_env!(:groupher_server, :search_artiments)
    endpoint_pid = Application.get_env(:groupher_server, :press_invalidation_test_pid)
    endpoint = System.get_env("PRESS_INTERNAL_URL")
    resource = System.get_env("PRESS_INTERNAL_RESOURCE")
    service_auth = Application.get_env(:groupher_server, GroupherServer.ServiceAuth.Client)
    response_status = Application.get_env(:groupher_server, :press_invalidation_test_status)

    on_exit(fn ->
      Application.put_env(:groupher_server, :search_artiments, search)

      if endpoint_pid do
        Application.put_env(:groupher_server, :press_invalidation_test_pid, endpoint_pid)
      else
        Application.delete_env(:groupher_server, :press_invalidation_test_pid)
      end

      restore_env("PRESS_INTERNAL_URL", endpoint)
      restore_env("PRESS_INTERNAL_RESOURCE", resource)

      if is_nil(service_auth) do
        Application.delete_env(:groupher_server, GroupherServer.ServiceAuth.Client)
      else
        Application.put_env(:groupher_server, GroupherServer.ServiceAuth.Client, service_auth)
      end

      if is_nil(response_status) do
        Application.delete_env(:groupher_server, :press_invalidation_test_status)
      else
        Application.put_env(:groupher_server, :press_invalidation_test_status, response_status)
      end
    end)

    :ok
  end

  test "an absent endpoint is an explicit local no-op" do
    System.delete_env("PRESS_INTERNAL_URL")

    assert {:ok, :pass} = Invalidation.invalidate("elixir")
  end

  test "an authentication failure is returned so the Outbox can retry" do
    System.put_env("PRESS_INTERNAL_URL", "https://press.invalid")
    System.put_env("PRESS_INTERNAL_RESOURCE", "https://press.invalid/#{System.unique_integer()}")
    Application.put_env(:groupher_server, GroupherServer.ServiceAuth.Client, [])

    assert {:error, :press_invalidation_auth_failed} = Invalidation.invalidate("elixir")
  end

  test "a successful authenticated request completes the delivery" do
    endpoint = start_endpoint(200)
    cache_token(endpoint)

    assert {:ok, :pass} = Invalidation.invalidate("elixir")
  end

  test "a non-success response is returned so the Outbox can retry" do
    endpoint = start_endpoint(503)
    cache_token(endpoint)

    assert {:error, {:press_invalidation_http_status, 503}} =
             Invalidation.invalidate("elixir")
  end

  test "a network failure is returned so the Outbox can retry" do
    endpoint = "http://127.0.0.1:1"
    cache_token(endpoint)

    assert {:error, :press_invalidation_request_failed} = Invalidation.invalidate("elixir")
  end

  test "配置更新在无端点时显式禁用，不向随后启用的服务补发" do
    {community, _post, _attrs, user} = mock_article(:post)
    command_id = Ecto.UUID.generate()
    System.delete_env("PRESS_INTERNAL_URL")

    assert {:ok, _} =
             CMS.Press.update_config(
               community,
               %{feed_enabled: true, feed_threads: [:post]},
               user,
               command_id
             )

    event =
      Repo.get_by!(Event,
        operation_ref: receipt_operation(user, command_id),
        event: "press.config_invalidation"
      )

    assert event.data == %{"slug" => community.slug, "target" => "disabled"}
    cache_token(start_endpoint(200))
    Application.put_env(:groupher_server, :press_invalidation_test_pid, self())
    assert {:ok, :pass} = deliver(GroupherServer.Jobs.CMSOutboxPress, event)
    refute_received {:press_invalidation_received, _}
  end

  test "定向配置缺少冻结字段时拒绝投递，不能按文章派生重新解析" do
    {:ok, community} = db_insert(:community)
    cache_token(start_endpoint(200))
    Application.put_env(:groupher_server, :press_invalidation_test_pid, self())

    with_jobs(fn ->
      {:ok, event} =
        Repo.transact_result(fn ->
          CMS.Press.handoff_invalidation(community, Ecto.UUID.generate())
        end)

      Repo.update!(Ecto.Changeset.change(event, data: %{}))
      assert {:ok, :pass} = deliver(GroupherServer.Jobs.CMSOutboxPress, event)

      assert %{status: :failed, last_error_code: "press_target_changed"} =
               Repo.get!(Event, event.id)

      refute_received {:press_invalidation_received, _}
    end)
  end

  test "the Press workflow leaves an authentication failure retryable" do
    {community, _post, _attrs, user} = mock_article(:post)
    command_id = Ecto.UUID.generate()
    System.put_env("PRESS_INTERNAL_URL", "https://press.invalid")
    System.put_env("PRESS_INTERNAL_RESOURCE", "https://press.invalid/#{System.unique_integer()}")

    assert {:ok, _config} =
             CMS.Press.update_config(
               community,
               %{feed_enabled: true, feed_threads: [:post]},
               user,
               command_id
             )

    operation_ref = receipt_operation(user, command_id)
    event = Repo.get_by!(Event, operation_ref: operation_ref, event: "press.config_invalidation")

    Application.put_env(:groupher_server, GroupherServer.ServiceAuth.Client, [])

    assert {:error, :press_invalidation_auth_failed} =
             GroupherServer.Jobs.CMSOutboxPress.perform(%Oban.Job{
               args: %{"event_id" => event.id},
               attempt: 1,
               max_attempts: 3
             })

    assert Repo.get!(Event, event.id).status == :retrying
  end

  test "配置失效的失败代次只允许原社区及冻结目标重新登记一次" do
    {community, _post, _attrs, user} = mock_article(:post)
    command = Ecto.UUID.generate()
    endpoint = "https://press.invalid"
    System.put_env("PRESS_INTERNAL_URL", endpoint)
    System.put_env("PRESS_INTERNAL_RESOURCE", "https://press.invalid/#{command}")
    Application.put_env(:groupher_server, GroupherServer.ServiceAuth.Client, [])

    assert {:ok, _} =
             CMS.Press.update_config(
               community,
               %{feed_enabled: true, feed_threads: [:post]},
               user,
               command
             )

    event =
      Repo.get_by!(Event,
        operation_ref: receipt_operation(user, command),
        event: "press.config_invalidation"
      )

    with_jobs(fn ->
      assert {:ok, :pass} =
               GroupherServer.Jobs.CMSOutboxPress.perform(%Oban.Job{
                 args: %{"event_id" => event.id},
                 attempt: 3,
                 max_attempts: 3
               })

      assert %{status: :failed, last_error_code: "press_invalidation_auth_failed"} =
               Repo.get!(Event, event.id)

      jobs = from(j in Oban.Job, where: j.args["event_id"] == ^event.id)
      Repo.delete_all(jobs)
      retry = fn -> CMS.retry_outbox_event(event.id, 1, user, "press auth corrected") end

      System.put_env("PRESS_INTERNAL_URL", "https://other.invalid")
      assert {:error, :press_target_changed} = retry.()
      refute Repo.exists?(jobs)
      refute Repo.exists?(from(r in CMS.Outbox.Retry, where: r.event_id == ^event.id))

      System.put_env("PRESS_INTERNAL_URL", endpoint)
      assert {:ok, %{outcome: :requeued}} = retry.()
      assert {:ok, %{outcome: :already_retried}} = retry.()
      assert Repo.aggregate(jobs, :count) == 1
      assert Repo.get!(Event, event.id).data == event.data
    end)
  end

  test "Press failure retries only its child" do
    {community, article_view, _attrs, _user} = mock_article(:post)

    operation_ref = Ecto.UUID.generate()

    {:ok, event} =
      enqueue_outbox(%{
        event: "article.visibility_changed",
        worker: GroupherServer.Jobs.CMSOutboxArticle,
        resource_type: "article",
        resource_id: article_view.id,
        operation_ref: operation_ref,
        dedupe_key: CMS.Outbox.DedupeKey.encode([article_view.id, "visibility"]),
        data: %{
          "community" => community.slug,
          "community_id" => community.id,
          "thread" => "post",
          "inner_id" => article_inner_id(article_view, community)
        }
      })

    System.put_env("PRESS_INTERNAL_URL", "https://press.invalid")
    System.put_env("PRESS_INTERNAL_RESOURCE", "https://press.invalid/#{System.unique_integer()}")
    Application.put_env(:groupher_server, GroupherServer.ServiceAuth.Client, [])

    assert {:ok, :pass} = deliver(GroupherServer.Jobs.CMSOutboxArticle, event)
    press = child(event, "press.cache_invalidation")

    assert {:error, :press_invalidation_auth_failed} =
             deliver(GroupherServer.Jobs.CMSOutboxPress, press)

    assert Repo.get!(Event, event.id).status == :done
    assert Repo.get!(Event, press.id).status == :retrying
    assert child(event, "article.search_sync").status == :waiting
    assert child(event, "article.cdn_purge").status == :waiting

    assert {:ok, :pass} =
             deliver(GroupherServer.Jobs.CMSOutboxSearch, child(event, "article.search_sync"))

    assert Repo.get!(Event, press.id).status == :retrying
  end

  test "Search failure cannot prevent visibility cache invalidation" do
    {community, article, _attrs, _user} = mock_article(:post)

    {:ok, event} =
      enqueue_outbox(%{
        event: "article.visibility_changed",
        worker: GroupherServer.Jobs.CMSOutboxArticle,
        resource_type: "article",
        resource_id: article.id,
        operation_ref: Ecto.UUID.generate(),
        dedupe_key: CMS.Outbox.DedupeKey.encode([article.id, "visibility", Ecto.UUID.generate()]),
        data: %{
          "community" => community.slug,
          "community_id" => community.id,
          "thread" => "post",
          "inner_id" => article_inner_id(article, community)
        }
      })

    endpoint = start_endpoint(200)
    cache_token(endpoint)
    Application.put_env(:groupher_server, :press_invalidation_test_pid, self())
    config = Application.fetch_env!(:groupher_server, :search_artiments)

    Application.put_env(
      :groupher_server,
      :search_artiments,
      Keyword.put(config, :platform, UnavailableSearch)
    )

    assert {:ok, :pass} =
             with_jobs(fn -> deliver(GroupherServer.Jobs.CMSOutboxArticle, event) end)

    press = child(event, "press.cache_invalidation")
    search = child(event, "article.search_sync")
    cdn = child(event, "article.cdn_purge")
    assert {:error, :search_unavailable} = deliver(GroupherServer.Jobs.CMSOutboxSearch, search)
    assert {:ok, :pass} = deliver(GroupherServer.Jobs.CMSOutboxPress, press)
    assert_receive {:press_invalidation_received, "/internal/invalidate"}, 1_000
    assert {:error, _} = deliver(GroupherServer.Jobs.CMSOutboxCDN, cdn)
    assert Repo.get!(Event, event.id).status == :done
    assert Repo.get!(Event, press.id).status == :done
    assert Repo.get!(Event, search.id).status == :retrying
    assert Repo.get!(Event, cdn.id).attempts == 1

    jobs_before = Repo.aggregate(Oban.Job, :count)
    assert {:ok, _} = with_jobs(fn -> CMS.Articles.Effects.dispatch(event) end)
    assert child(event, "press.cache_invalidation").id == press.id
    assert Repo.get!(Event, press.id).status == :done
    assert Repo.aggregate(Oban.Job, :count) == jobs_before

    assert Repo.aggregate(
             from(e in Event, where: e.operation_ref == ^event.operation_ref),
             :count
           ) == 4

    for {worker, leaf, queue} <- [
          {GroupherServer.Jobs.CMSOutboxPress, press, "press"},
          {GroupherServer.Jobs.CMSOutboxSearch, search, "search"},
          {GroupherServer.Jobs.CMSOutboxCDN, cdn, "cloudflare_purge"}
        ] do
      assert Repo.exists?(
               from(j in Oban.Job,
                 where:
                   j.worker == ^Oban.Worker.to_string(worker) and j.queue == ^queue and
                     fragment("?->>'event_id' = ?", j.args, ^leaf.id)
               )
             )
    end
  end

  test "publication and review facts each create three independent intents" do
    {community, article, _attrs, _user} = mock_article(:post)
    snapshot_id = Repo.get_by!(ArticlePublic, article_id: article.id).snapshot_id

    for type <- [
          "article.published",
          "article.updated",
          "article.visibility_changed",
          "article.review_changed"
        ] do
      {:ok, event} =
        enqueue_outbox(%{
          event: type,
          worker: GroupherServer.Jobs.CMSOutboxArticle,
          resource_type: "article",
          resource_id: article.id,
          operation_ref: Ecto.UUID.generate(),
          dedupe_key: CMS.Outbox.DedupeKey.encode([article.id, type]),
          data: %{
            article_id: article.id,
            community: community.slug,
            community_id: community.id,
            thread: "post",
            inner_id: article_inner_id(article, community),
            snapshot_id: snapshot_id
          }
        })

      assert {:ok, :pass} = deliver(GroupherServer.Jobs.CMSOutboxArticle, event)
      assert child(event, "article.cdn_purge").data["source_event"] == type
      assert child(event, "article.search_sync").resource_id == to_string(article.id)
      assert child(event, "press.cache_invalidation").resource_id == to_string(community.id)
    end
  end

  defp enqueue_outbox(attrs) do
    case GroupherServer.Repo.transaction(fn -> CMS.Outbox.send(attrs) end) do
      {:ok, result} -> result
      {:error, reason} -> {:error, reason}
    end
  end

  test "fanout rolls back all siblings if a later intent cannot be persisted" do
    {community, _article, _attrs, _user} = mock_article(:post)
    identity = Ecto.UUID.generate()

    malformed = %{
      id: identity,
      event: "article.updated",
      operation_ref: Ecto.UUID.generate(),
      resource_type: nil,
      resource_id: "invalid",
      data: %{"community_id" => community.id}
    }

    jobs_before = Repo.aggregate(Oban.Job, :count)
    assert {:error, _} = with_jobs(fn -> CMS.Articles.Effects.dispatch(malformed) end)
    refute Repo.exists?(from(e in Event, where: e.id == ^identity))
    assert Repo.aggregate(Oban.Job, :count) == jobs_before
  end

  defp with_jobs(action) do
    unless Oban.Registry.whereis(Oban) do
      start_supervised!({Oban, repo: Repo, testing: :manual, plugins: false, queues: false})
    end

    previous = Application.get_env(:groupher_server, :env)
    Application.put_env(:groupher_server, :env, :dev)

    try do
      action.()
    after
      Application.put_env(:groupher_server, :env, previous)
    end
  end

  defp child(parent, type) do
    Repo.get_by!(Event, operation_ref: parent.operation_ref, event: type)
  end

  defp deliver(worker, event) do
    worker.perform(%Oban.Job{args: %{"event_id" => event.id}, attempt: 1, max_attempts: 3})
  end

  test "交接事务提交前退出回滚，提交后退出保留完整意图和唤醒" do
    alias Ecto.Adapters.SQL.Sandbox
    start_supervised!({Oban, repo: Repo, testing: :manual, plugins: false, queues: false})
    cache_token(start_endpoint(200))
    {:ok, community} = db_insert(:community)
    ref = Ecto.UUID.generate()
    parent = self()

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        if event = Repo.get_by(Event, operation_ref: ref, event: "press.config_invalidation") do
          Repo.delete_all(from(j in Oban.Job, where: j.args["event_id"] == ^event.id))
          Repo.delete!(event)
        end
      end)
    end)

    for phase <- [:before_commit, :after_commit] do
      {pid, monitor} =
        spawn_monitor(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            {:ok, _} =
              Repo.transact_result(fn ->
                {:ok, event} = CMS.Press.handoff_invalidation(community, ref)
                {:ok, :registered} = CMS.Press.verify_invalidation(community, ref)

                if phase == :before_commit do
                  send(parent, {:ready, event.id})
                  Process.sleep(5_000)
                end

                {:ok, event}
              end)

            event = Repo.get_by!(Event, operation_ref: ref, event: "press.config_invalidation")
            send(parent, {:ready, event.id})
            Process.sleep(5_000)
          end)
        end)

      assert_receive {:ready, id}, 3_000
      Process.exit(pid, :kill)
      assert_receive {:DOWN, ^monitor, :process, ^pid, :killed}, 3_000

      Sandbox.unboxed_run(Repo, fn ->
        jobs = from(j in Oban.Job, where: j.args["event_id"] == ^id)

        if phase == :before_commit do
          refute Repo.get(Event, id)
          refute Repo.exists?(jobs)
        else
          assert %{status: :waiting, operation_ref: ^ref} = Repo.get!(Event, id)
          assert Repo.aggregate(jobs, :count) == 1
        end
      end)
    end
  end

  test "定向登记只接受冻结范围和真实任务，补扫只重建原意图", _context do
    {:ok, community} = db_insert(:community)
    ref = Ecto.UUID.generate()
    System.delete_env("PRESS_INTERNAL_URL")

    assert {:error, :press_target_unavailable} =
             Repo.transact_result(fn -> CMS.Press.handoff_invalidation(community, ref) end)

    cache_token(start_endpoint(200))

    with_jobs(fn ->
      assert {:ok, event} =
               Repo.transact_result(fn ->
                 with {:ok, event} <- CMS.Press.handoff_invalidation(community, ref),
                      {:ok, :registered} <- CMS.Press.verify_invalidation(community, ref) do
                   {:ok, event}
                 end
               end)

      assert {:ok, same} =
               Repo.transact_result(fn -> CMS.Press.handoff_invalidation(community, ref) end)

      assert same.id == event.id

      assert {:error, {:outbox_payload_conflict, _}} =
               Repo.transact_result(fn ->
                 CMS.Press.handoff_invalidation(%{community | slug: "other"}, ref)
               end)

      jobs = from(j in Oban.Job, where: j.args["event_id"] == ^event.id)
      assert {1, _} = Repo.delete_all(jobs)

      assert {:error, :handoff_unverified} =
               Repo.transact_result(fn -> CMS.Press.verify_invalidation(community, ref) end)

      Repo.update!(
        Ecto.Changeset.change(event, available_at: DateTime.add(DateTime.utc_now(:second), -600))
      )

      assert {:ok, _} = CMS.reconcile_outbox_schedules()
      assert {:ok, _} = CMS.reconcile_outbox_schedules()
      assert Repo.aggregate(jobs, :count) == 1
      assert {:ok, :pass} = deliver(GroupherServer.Jobs.CMSOutboxPress, event)
      assert %{status: :done, attempts: 1} = Repo.get!(Event, event.id)
    end)
  end

  test "受理结果不明冻结原尝试，拒绝人工重提和迟到任务", _context do
    {:ok, community} = db_insert(:community)
    cache_token(start_endpoint(503))

    with_jobs(fn ->
      assert {:ok, event} =
               Repo.transact_result(fn ->
                 CMS.Press.handoff_invalidation(community, Ecto.UUID.generate())
               end)

      assert {:ok, :pass} = deliver(GroupherServer.Jobs.CMSOutboxPress, event)

      assert %{
               status: :failed,
               last_error_code: "press_outcome_unknown",
               failure_generation: 1,
               locked_by: attempt
             } =
               Repo.get!(Event, event.id)

      assert is_binary(attempt)
      assert {:error, :outbox_event_failed} = deliver(GroupherServer.Jobs.CMSOutboxPress, event)

      assert {:error, :press_recovery_frozen} =
               CMS.Outbox.Recovery.requeue(
                 event.id,
                 1,
                 Ecto.UUID.generate(),
                 GroupherServer.Jobs.CMSOutboxPress,
                 %{initiator_type: "user", actor_id: 1, reason: "retry"}
               )

      assert Repo.get!(Event, event.id).attempts == 1
    end)
  end

  test "配置失效遇到 401 或 403 后可以在鉴权恢复时重新投递" do
    {:ok, community} = db_insert(:community)
    cache_token(start_endpoint(401))
    Application.put_env(:groupher_server, :press_invalidation_test_pid, self())

    with_jobs(fn ->
      for status <- [401, 403] do
        Application.put_env(:groupher_server, :press_invalidation_test_status, status)

        {:ok, event} =
          Repo.transact_result(fn ->
            CMS.Press.handoff_invalidation(community, Ecto.UUID.generate())
          end)

        assert {:error, :press_invalidation_auth_failed} =
                 deliver(GroupherServer.Jobs.CMSOutboxPress, event)

        assert_received {:press_invalidation_received, "/internal/invalidate"}
        assert %{status: :retrying, attempts: 1, locked_by: nil} = Repo.get!(Event, event.id)

        Application.put_env(:groupher_server, :press_invalidation_test_status, 200)
        assert {:ok, :pass} = deliver(GroupherServer.Jobs.CMSOutboxPress, event)
        assert_received {:press_invalidation_received, "/internal/invalidate"}
        assert %{status: :done, attempts: 2} = Repo.get!(Event, event.id)
        refute_received {:press_invalidation_received, _}
      end
    end)
  end

  test "完成或冻结写入抛错后，保留原领取且不再投递配置失效" do
    {:ok, community} = db_insert(:community)
    cache_token(start_endpoint(200))
    Application.put_env(:groupher_server, :press_invalidation_test_pid, self())

    with_jobs(fn ->
      for status <- [200, 503] do
        Application.put_env(:groupher_server, :press_invalidation_test_status, status)

        {:ok, event} =
          Repo.transact_result(fn ->
            CMS.Press.handoff_invalidation(community, Ecto.UUID.generate())
          end)

        observer_key = {Repo, :scenario_query_observer}

        previous =
          Process.put(observer_key, fn
            :update_all, _query ->
              Process.delete(observer_key)
              raise "injected Press outcome write failure"

            _, _query ->
              :ok
          end)

        try do
          assert {:error, %RuntimeError{message: "injected Press outcome write failure"}} =
                   deliver(GroupherServer.Jobs.CMSOutboxPress, event)
        after
          if previous, do: Process.put(observer_key, previous), else: Process.delete(observer_key)
        end

        assert_received {:press_invalidation_received, "/internal/invalidate"}

        assert %{status: :running, locked_by: attempt, attempts: 1} =
                 claimed = Repo.get!(Event, event.id)

        assert is_binary(attempt)
        assert {:snooze, _} = deliver(GroupherServer.Jobs.CMSOutboxPress, event)

        Repo.update!(
          Ecto.Changeset.change(claimed, locked_at: DateTime.add(DateTime.utc_now(:second), -600))
        )

        assert {:ok, :pass} = deliver(GroupherServer.Jobs.CMSOutboxPress, event)

        assert %{
                 status: :failed,
                 last_error_code: "press_outcome_unknown",
                 locked_by: ^attempt,
                 attempts: 1
               } = Repo.get!(Event, event.id)

        refute_received {:press_invalidation_received, _}
      end
    end)
  end

  test "冻结目标变更和未知的过期领取都不再次投递", _context do
    {:ok, community} = db_insert(:community)
    endpoint = start_endpoint(200)
    cache_token(endpoint)
    Application.put_env(:groupher_server, :press_invalidation_test_pid, self())

    with_jobs(fn ->
      {:ok, event} =
        Repo.transact_result(fn ->
          CMS.Press.handoff_invalidation(community, Ecto.UUID.generate())
        end)

      System.put_env("PRESS_INTERNAL_URL", "https://press.invalid")
      assert {:ok, :pass} = deliver(GroupherServer.Jobs.CMSOutboxPress, event)

      assert %{status: :failed, last_error_code: "press_target_changed"} =
               Repo.get!(Event, event.id)

      cache_token(endpoint)

      {:ok, event} =
        Repo.transact_result(fn ->
          CMS.Press.handoff_invalidation(community, Ecto.UUID.generate())
        end)

      Repo.update!(
        Ecto.Changeset.change(event,
          status: :running,
          attempts: 1,
          locked_by: "old-attempt",
          locked_at: DateTime.add(DateTime.utc_now(:second), -600)
        )
      )

      assert {:ok, :pass} = deliver(GroupherServer.Jobs.CMSOutboxPress, event)

      assert %{
               status: :failed,
               last_error_code: "press_outcome_unknown",
               locked_by: "old-attempt",
               attempts: 1
             } =
               Repo.get!(Event, event.id)

      refute_received {:press_invalidation_received, _}
    end)
  end

  test "configuration registration and replay share the receipt operation identity" do
    {community, _post, _attrs, user} = mock_article(:post)
    command_id = Ecto.UUID.generate()
    attrs = %{feed_enabled: true, feed_threads: [:post]}
    assert {:ok, _} = CMS.Press.update_config(community, attrs, user, command_id)
    operation_ref = receipt_operation(user, command_id)
    assert operation_ref != command_id
    assert {:ok, _} = CMS.Press.update_config(community, attrs, user, command_id)

    intents =
      from(e in Event,
        where:
          e.event == "press.config_invalidation" and
            e.operation_ref in ^[operation_ref, command_id],
        select: e.operation_ref
      )

    assert Repo.all(intents) == [operation_ref]
  end

  test "a completed Command replay does not manufacture another invalidation identity" do
    {community, _post, _attrs, user} = mock_article(:post)
    command_id = Ecto.UUID.generate()

    assert {:ok, _config} =
             CMS.Press.update_config(
               community,
               %{feed_enabled: true, feed_threads: [:post]},
               user,
               command_id
             )

    event =
      Repo.get_by!(Event,
        operation_ref: receipt_operation(user, command_id),
        event: "press.config_invalidation"
      )

    Repo.delete_all(
      from(job in Oban.Job, where: fragment("?->>'event_id' = ?", job.args, ^event.id))
    )

    Repo.delete!(event)

    assert {:ok, _replayed} =
             CMS.Press.update_config(
               community,
               %{feed_enabled: true, feed_threads: [:post]},
               user,
               command_id
             )

    refute Repo.exists?(
             from(e in Event,
               where:
                 e.event == "press.config_invalidation" and
                   e.operation_ref in ^[event.operation_ref, command_id]
             )
           )
  end

  defp receipt_operation(user, command_id) do
    Repo.get_by!(CommandReceipt, initiator_key: to_string(user.id), command_id: command_id).operation_ref
  end

  defp start_endpoint(status) do
    ref = Module.concat(__MODULE__, "Endpoint#{System.unique_integer([:positive])}")
    Application.put_env(:groupher_server, :press_invalidation_test_status, status)
    {:ok, _pid} = Plug.Cowboy.http(Endpoint, [], port: 0, ref: ref)
    on_exit(fn -> Plug.Cowboy.shutdown(ref) end)

    "http://127.0.0.1:#{:ranch.get_port(ref)}"
  end

  defp cache_token(endpoint) do
    resource = "#{endpoint}/internal"
    System.put_env("PRESS_INTERNAL_URL", endpoint)
    System.put_env("PRESS_INTERNAL_RESOURCE", resource)

    :ets.insert(
      :groupher_service_token_cache,
      {{resource, ["press:cache:invalidate"]}, "test-service-token",
       System.system_time(:second) + 3_600}
    )
  end

  defp restore_env(name, nil), do: System.delete_env(name)
  defp restore_env(name, value), do: System.put_env(name, value)
end
