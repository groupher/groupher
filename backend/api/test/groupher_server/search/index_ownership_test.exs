defmodule GroupherServer.Search.IndexOwnershipTest do
  @moduledoc "隔离写权、原请求代次与外部确认的故障取证。"
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, EventHub, Repo, Search}
  alias Search.Model.{ExternalAttempt, WriterState}
  alias Search.IndexOwnership

  @target %{
    provider: "isolated",
    account: "account-a",
    environment: "test",
    index: "article-index"
  }

  setup do
    assert {:ok, %{mode: :legacy, generation: 1}} =
             IndexOwnership.bind(@target, Ecto.UUID.generate())

    previous = Application.get_env(:groupher_server, :search_writer_target)
    Application.put_env(:groupher_server, :search_writer_target, Map.put(@target, :generation, 1))

    on_exit(fn ->
      if is_nil(previous) do
        Application.delete_env(:groupher_server, :search_writer_target)
      else
        Application.put_env(:groupher_server, :search_writer_target, previous)
      end
    end)
  end

  test "冻结只允许原代已登记请求排空，拒绝迟到响应和跨命名空间写入" do
    operation = Ecto.UUID.generate()
    assert {:ok, attempt} = request(operation, %{keys: ["a"]})
    assert {:ok, ^attempt} = request(operation, %{keys: ["a"]})
    assert {:error, :search_request_conflict} = request(operation, %{keys: ["b"]})

    assert {:error, :search_writer_mismatch} =
             Repo.transact_result(fn ->
               IndexOwnership.admit_legacy(%{@target | account: "account-b"}, 1)
             end)

    assert {:ok, %{mode: :draining, generation: 1}} =
             IndexOwnership.freeze(@target, 1, Ecto.UUID.generate())

    assert {:error, :legacy_frozen} = request(Ecto.UUID.generate(), %{keys: ["a"]})

    assert {:error, :legacy_pending} =
             IndexOwnership.resume_legacy(@target, 1, Ecto.UUID.generate())

    assert {:ok, %{state: :unknown} = started} = IndexOwnership.start(@target, attempt)
    assert {:error, :stale_search_attempt} = IndexOwnership.start(@target, attempt)

    assert {:ok, %{state: :submitted} = submitted} =
             IndexOwnership.submitted(@target, started, "task-1")

    assert {:error, :task_mismatch} = IndexOwnership.confirmed(@target, submitted, "task-2")
    assert {:ok, %{state: :confirmed}} = IndexOwnership.confirmed(@target, submitted, "task-1")

    assert {:ok, %{mode: :legacy, generation: 2}} =
             IndexOwnership.resume_legacy(@target, 1, Ecto.UUID.generate())

    assert {:error, :search_writer_mismatch} =
             IndexOwnership.confirmed(@target, submitted, "task-1")

    assert {:error, :search_writer_mismatch} =
             IndexOwnership.freeze(@target, 1, Ecto.UUID.generate())
  end

  test "发送前退出留下未知证据，不能重发或认领旧代" do
    assert {:ok, attempt} = request(Ecto.UUID.generate(), %{keys: ["unconfirmed"]})
    assert {:ok, _} = IndexOwnership.start(@target, attempt)
    row = Repo.get_by!(ExternalAttempt, operation_ref: attempt.operation_ref)
    assert row.state == :unknown
    assert row.generation == 1
    assert is_nil(row.task_ref)
    assert {:error, :legacy_pending} = IndexOwnership.freeze(@target, 1, Ecto.UUID.generate())

    assert {:error, :search_writer_state_mismatch} =
             IndexOwnership.resume_legacy(@target, 1, Ecto.UUID.generate())

    assert {:error, :stale_search_attempt} = IndexOwnership.start(@target, row)
  end

  test "同一供应商任务凭据不能确认两份请求" do
    assert {:ok, first} = request(Ecto.UUID.generate(), %{keys: ["first"]})
    assert {:ok, second} = request(Ecto.UUID.generate(), %{keys: ["second"]})
    assert {:ok, first} = IndexOwnership.start(@target, first)
    assert {:ok, second} = IndexOwnership.start(@target, second)
    assert {:ok, _} = IndexOwnership.submitted(@target, first, "shared-task")
    assert {:error, %Ecto.Changeset{}} = IndexOwnership.submitted(@target, second, "shared-task")

    assert %{state: :unknown, task_ref: nil} =
             Repo.get_by!(ExternalAttempt, operation_ref: second.operation_ref)
  end

  test "接管要求正式来源，未派发事实与未消费工作分别阻断切换" do
    previous = Application.get_env(:groupher_server, :event_hub_live_scopes, [])

    on_exit(fn ->
      Application.put_env(:groupher_server, :event_hub_live_scopes, previous)
      EventHub.install_registry!()
    end)

    Application.put_env(:groupher_server, :event_hub_live_scopes, [])
    EventHub.install_registry!()
    assert {:ok, _} = IndexOwnership.freeze(@target, 1, Ecto.UUID.generate())

    assert {:error, :event_hub_disabled} =
             IndexOwnership.take_over(@target, 1, Ecto.UUID.generate())

    Application.put_env(:groupher_server, :event_hub_live_scopes, [:search])
    registry = EventHub.install_registry!()
    {_, article, _, _} = mock_article(:post)

    event =
      Repo.one!(
        from(e in EventHub.Model.Event,
          where: e.type == "artiment_search_source" and e.payload["article_id"] == ^article.id
        )
      )

    assert {:error, :legacy_pending} = IndexOwnership.take_over(@target, 1, Ecto.UUID.generate())
    assert {:ok, _} = EventHub.handoff(registry, event.id, %{})
    assert {:error, :legacy_pending} = IndexOwnership.take_over(@target, 1, Ecto.UUID.generate())
    assert {:ok, [%{status: :completed}]} = EventHub.consume(registry, :artiment_search, 0, 1)
  end

  test "缺控制行或版本不符时拒绝，操作号不提供新的发送权" do
    assert {:error, :transaction_required} = IndexOwnership.admit_legacy(@target, 1)
    assert {:error, :invalid_search_target} = IndexOwnership.target(%{@target | account: ""})
    assert {:ok, one} = IndexOwnership.target(@target)
    assert {:ok, two} = IndexOwnership.target(%{@target | environment: "dev"})
    assert one.task_namespace == two.task_namespace
    refute one.index_name == two.index_name

    # 仅在本用例的 Sandbox 内模拟目标索引尚未建立，保留其他索引的记录。
    logical =
      Repo.one!(
        from(w in WriterState, where: w.index_name == ^one.index_name, select: w.logical_index)
      )

    Repo.delete_all(
      from(a in "external_attempts", prefix: "search", where: a.logical_index == ^logical)
    )

    Repo.delete_all(from(w in WriterState, where: w.index_name == ^one.index_name))

    assert {:error, :missing_search_writer} =
             IndexOwnership.freeze(@target, 1, Ecto.UUID.generate())
  end

  test "未装配来源时旧生产者返回原错误" do
    key = {EventHub.Registry, :registry}
    registry = :persistent_term.get(key)
    :persistent_term.erase(key)
    on_exit(fn -> :persistent_term.put(key, registry) end)

    assert {:error, :event_hub_not_started} =
             Search.legacy_intent(fn -> flunk("未装配时不可登记旧请求") end)
  end

  test "冻结阻止周期再生、旧任务和平台入口，仍保留统计发布" do
    {_, article, _, actor} = mock_article(:post)
    assert {:ok, _} = IndexOwnership.freeze(@target, 1, Ecto.UUID.generate())

    assert {:error, :missing_search_sources} =
             CMS.Interactions.Consumers.Publications.enqueue_due_reconciliations()

    previous = Application.get_env(:groupher_server, :event_hub_live_scopes, [])
    Application.put_env(:groupher_server, :event_hub_live_scopes, [:search])
    EventHub.install_registry!()

    on_exit(fn ->
      Application.put_env(:groupher_server, :event_hub_live_scopes, previous)
      EventHub.install_registry!()
    end)

    assert {:ok, 0} = CMS.Interactions.Consumers.Publications.enqueue_due_reconciliations()
    assert {:ok, :pass} = CMS.SearchArtiments.Indexer.enqueue_upsert(article)

    assert {:ok, :pass} =
             GroupherServer.Jobs.search_index(:sync_article_metrics, :post, article.id)

    assert {:error, :legacy_frozen} = CMS.SearchArtiments.update_metrics([])
    assert {:error, :legacy_frozen} = CMS.SearchArtiments.delete([])
    assert {:error, :legacy_frozen} = CMS.SearchArtiments.upsert([])
    assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
    GroupherServer.Test.PostUpvoteFixture.project!(article)

    assert %{upvotes_count: 1} =
             Map.fetch!(CMS.Interactions.counts([article]), {:post, article.id})

    refute Repo.exists?(
             from(p in CMS.Interactions.Model.ConsumerProgress,
               where: p.consumer == "search" and p.target_ref == ^article.id
             )
           )

    assert {:ok, _} = IndexOwnership.resume_legacy(@target, 1, Ecto.UUID.generate())

    assert {:error, :search_writer_mismatch} =
             CMS.Interactions.Consumers.Publications.enqueue_due_reconciliations()
  end

  defp request(operation, body) do
    Repo.transact_result(fn ->
      IndexOwnership.prepare(@target, 1, operation, "item", :upsert, body)
    end)
  end
end
