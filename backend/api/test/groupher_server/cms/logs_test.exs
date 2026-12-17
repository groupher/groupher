defmodule GroupherServer.Test.CMS.LogsTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.{CMS, Observer, Repo}
  alias Observer.Diagnostics.Model.Event

  test "命令事件丢弃有可见 warning 且不阻断原事务" do
    import ExUnit.CaptureLog
    Logger.metadata(http_request_id: "dropped-request", community_id: -1)

    output =
      capture_log(fn ->
        assert {:ok, :dropped} =
                 Repo.transact(fn ->
                   CMS.Logs.CommandEvents.record("1", Ecto.UUID.generate(), nil, "committed")
                 end)
      end)

    assert output =~ "Community diagnostic command event dropped"
    Logger.reset_metadata()
  end

  test "校验错误使用声明错误并记为 invalid，而非权限拒绝" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, scope} = CMS.community_passport_scope(owner, community)

    for id <- [0, -1, "1", false] do
      assert {:error, %{code: 4588}} =
               CMS.logs_read(community, owner, :stats, %{job_id: id}, scope)
    end

    assert {:error, %{code: 4589}} =
             CMS.logs_read(
               community,
               owner,
               :stats,
               %{after: DateTime.utc_now(), before: DateTime.add(DateTime.utc_now(), -1, :day)},
               scope
             )

    audits =
      Repo.all(
        from(a in Observer.Diagnostics.Model.ReadAudit,
          where: a.community_id == ^community.id,
          select: a.outcome
        )
      )

    assert audits == List.duplicate("invalid", 5)
  end

  test "超大 rebuild 输入在同一事务内分块保存" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    ticket = Ecto.UUID.generate()

    changes =
      for id <- 1..12_000 do
        %{
          id: id,
          ticket_ids: [ticket],
          operation_ref: Ecto.UUID.generate(),
          initiator_key: to_string(id)
        }
      end

    assert {:ok, event} =
             Repo.transact(fn ->
               CMS.Logs.record_batch(community.id, changes, %{}, "rebuilt", 1)
             end)

    assert Repo.aggregate(
             from(i in Observer.Diagnostics.Model.Input, where: i.event_id == ^event.event_id),
             :count,
             :id
           ) == 12_000
  end

  test "Receipt 中抛出的异常仍记录回滚事件并保留原异常" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    command_id = Ecto.UUID.generate()
    Logger.metadata(http_request_id: "exception-request", community_id: community.id)

    assert_raise RuntimeError, "forced command exception", fn ->
      CMS.Command.Receipt.execute(
        owner,
        command_id,
        "article.update",
        "post",
        "1",
        %{},
        fn _ -> raise "forced command exception" end,
        CMS.Interactions.Reactions.UpvoteConfirmation
      )
    end

    assert %{outcome: "rolled_back", operation_ref: nil} =
             Repo.get_by!(Event, command_id: command_id)

    Logger.reset_metadata()
  end

  test "Receipt 待确认结果不误报回滚，已知失败仍记录回滚" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    Logger.metadata(http_request_id: "pending-request", community_id: community.id)
    on_exit(fn -> Logger.reset_metadata() end)

    for {reason, outcome, phase, level} <- [
          {CMS.ErrorCat.command_resolution_pending(), "unknown", "confirmation", "warning"},
          {CMS.ErrorCat.command_result_unavailable(), "rolled_back", "command", "error"}
        ] do
      command_id = Ecto.UUID.generate()

      assert {:error, ^reason} =
               CMS.Command.Receipt.execute(
                 owner,
                 command_id,
                 "article.update",
                 "post",
                 "1",
                 %{},
                 fn _ -> {:error, reason} end,
                 CMS.Interactions.Reactions.UpvoteConfirmation
               )

      event = Repo.get_by!(Event, command_id: command_id)
      assert event.outcome == outcome
      assert event.phase == phase
      assert event.level == level
      assert event.event == "command." <> outcome
      assert event.initiator_type == "user"
      assert event.operation_ref == nil
      assert event.error_code == Integer.to_string(reason.code)
    end
  end

  test "retention 的 snooze 排期任务与下一次 cron 合并" do
    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})
    worker = GroupherServer.Jobs.CommunityLoggerRetention
    assert {:ok, first} = Oban.insert(worker.new(%{}))

    Repo.update_all(from(j in Oban.Job, where: j.id == ^first.id),
      set: [
        state: "scheduled",
        scheduled_at: DateTime.add(DateTime.utc_now(), 1, :day),
        inserted_at: DateTime.add(DateTime.utc_now(), -2, :day)
      ]
    )

    assert {:ok, duplicate} = Oban.insert(worker.new(%{}))
    assert duplicate.id == first.id
    assert duplicate.conflict?
  end

  test "新事件在命令事务内插入后不重复查询" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    handler = {__MODULE__, make_ref()}
    caller = self()
    ref = make_ref()
    event = Repo.config()[:telemetry_prefix] ++ [:query]

    :ok =
      :telemetry.attach(
        handler,
        event,
        fn _, _, metadata, _ ->
          if self() == caller and String.contains?(metadata.query, "diagnostic_events") do
            cond do
              String.starts_with?(metadata.query, "INSERT") -> send(caller, {ref, :event_write})
              String.starts_with?(metadata.query, "SELECT") -> send(caller, {ref, :event_read})
              true -> :ok
            end
          end
        end,
        nil
      )

    try do
      assert {:ok, %{event_id: id}} =
               Repo.transact(fn ->
                 Observer.diagnostic_record(%{
                   community_id: community.id,
                   component: "command",
                   event: "command.completed",
                   level: "info",
                   outcome: "completed"
                 })
               end)

      assert is_binary(id)
      assert_received {^ref, :event_write}
      refute_received {^ref, :event_read}
    after
      :telemetry.detach(handler)
    end
  end

  test "首版不接受没有采集源的 HTTP component，HTTP ID 筛选仍可用" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, scope} = CMS.community_passport_scope(owner, community)

    assert {:error, %{code: 4588}} =
             CMS.logs_read(community, owner, :stats, %{component: "http"}, scope)

    assert {:error, %Ecto.Changeset{}} =
             Observer.diagnostic_record(%{
               community_id: community.id,
               component: "http",
               event: "http.completed",
               level: "info",
               outcome: "completed"
             })

    {:ok, event} =
      Observer.diagnostic_record(%{
        community_id: community.id,
        component: "command",
        event: "command.completed",
        level: "info",
        outcome: "completed",
        http_request_id: "http-filter",
        occurred_at: DateTime.add(DateTime.utc_now(), -60, :second)
      })

    assert {:ok, %{entries: [found]}} =
             CMS.logs_read(community, owner, :list, %{http_request_id: "http-filter"}, scope)

    assert found.event_id == event.event_id
  end

  test "文章点赞经 FrontDesk 绑定社区后保存请求关联" do
    {community, article, _, actor} = mock_article(:blog)
    request_id = "logger-article-request"
    command_id = Ecto.UUID.generate()
    Logger.metadata(http_request_id: request_id)

    query =
      "mutation($article:ArticlePathInput!,$cmd:ID!){upvoteBlog(article:$article,commandId:$cmd){commandId}}"

    assert {:ok, %{data: %{"upvoteBlog" => %{"commandId" => ^command_id}}}} =
             Absinthe.run(query, GroupherServerWeb.Schema,
               variables: %{
                 "article" => %{
                   "community" => community.slug,
                   "thread" => "BLOG",
                   "innerId" => to_string(article.inner_id)
                 },
                 "cmd" => command_id
               },
               context: %{cur_user: actor}
             )

    assert %{community_id: id, operation_ref: ref} =
             Repo.get_by!(Event, http_request_id: request_id)

    assert id == community.id
    assert is_binary(ref)
    Logger.reset_metadata()
  end

  test "评论点赞经 FrontDesk 绑定实际请求社区" do
    {community, article, _, actor} = mock_article(:blog)

    {:ok, comment} =
      CMS.Comments.create_comment(
        :blog,
        article,
        mock_comment("logger comment"),
        actor,
        Ecto.UUID.generate()
      )

    request_id = "logger-comment-request"
    Logger.metadata(http_request_id: request_id)

    query =
      "mutation($comment:CommentPathInput!,$cmd:ID!){upvoteComment(comment:$comment,commandId:$cmd){innerId}}"

    assert {:ok, %{data: %{"upvoteComment" => %{"innerId" => _}}}} =
             Absinthe.run(query, GroupherServerWeb.Schema,
               variables: %{
                 "comment" => %{
                   "article" => %{
                     "community" => community.slug,
                     "thread" => "BLOG",
                     "innerId" => to_string(article.inner_id)
                   },
                   "innerId" => to_string(comment.inner_id)
                 },
                 "cmd" => Ecto.UUID.generate()
               },
               context: %{cur_user: actor}
             )

    assert %{community_id: id} = Repo.get_by!(Event, http_request_id: request_id)
    assert id == community.id
    Logger.reset_metadata()
  end

  test "请求详情沿操作身份找到后台批次，批次详情也能找到请求" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    ref = Ecto.UUID.generate()

    {:ok, request} =
      Observer.diagnostic_record(%{
        community_id: community.id,
        component: "command",
        event: "command.committed",
        http_request_id: "related-request",
        level: "info",
        outcome: "committed",
        operation_ref: ref
      })

    input = %{
      id: 301,
      ticket_ids: [Ecto.UUID.generate()],
      operation_ref: ref,
      initiator_key: to_string(owner.id)
    }

    {:ok, {lock, batch}} =
      Repo.transact(fn ->
        with {:ok, lock} <-
               CMS.Logs.record_batch(
                 community.id,
                 [input],
                 %{job_id: 42, attempt: 1},
                 "lock_wait",
                 1
               ),
             {:ok, batch} <-
               CMS.Logs.record_batch(
                 community.id,
                 [input],
                 %{job_id: 42, attempt: 1},
                 "published",
                 5
               ) do
          {:ok, {lock, batch}}
        end
      end)

    {:ok, scope} = CMS.community_passport_scope(owner, community)

    for event <- [request, batch] do
      {:ok, detail} =
        CMS.logs_read(
          community,
          owner,
          :detail,
          %{
            event_id: event.event_id,
            ticket_id: hd(input.ticket_ids),
            http_request_id: event.http_request_id,
            job_id: event.job_id,
            before: DateTime.add(DateTime.utc_now(), 1, :second)
          },
          scope
        )

      assert Enum.map(detail.related_events, & &1.event_id) ==
               [request.event_id, lock.event_id, batch.event_id]
    end
  end

  test "确认事务保存逐条输入，回滚时事件与关联一起撤销" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    ticket = Ecto.UUID.generate()
    changes = [%{id: 301, operation_ref: nil, initiator_key: nil, ticket_ids: [ticket]}]

    assert {:error, :abort} =
             Repo.transact(fn ->
               assert {:ok, event} =
                        CMS.Logs.record_batch(
                          community.id,
                          changes,
                          %{job_id: 42, attempt: 1},
                          "published",
                          5
                        )

               assert Repo.get_by!(Observer.Diagnostics.Model.Input, event_id: event.event_id).ticket_id ==
                        ticket

               {:error, :abort}
             end)

    refute Repo.get_by(Event, community_id: community.id, job_id: 42)

    assert {:ok, event} =
             Repo.transact(fn ->
               CMS.Logs.record_batch(
                 community.id,
                 changes,
                 %{job_id: 42, attempt: 2},
                 "published",
                 5
               )
             end)

    assert event.attempt == 2

    assert Repo.get_by!(Observer.Diagnostics.Model.Input, event_id: event.event_id).change_id ==
             301
  end

  test "事务外写入使用普通语句，约束错误返回 changeset" do
    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
      assert {:error, %Ecto.Changeset{}} =
               Observer.diagnostic_record(%{
                 community_id: -1,
                 component: "command",
                 event: "command.failed",
                 level: "error",
                 outcome: "rolled_back"
               })
    end)
  end

  test "同一任务尝试的阶段重投保留原输入，真正重试独立记录" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    initial_ticket = Ecto.UUID.generate()
    later_ticket = Ecto.UUID.generate()
    initial = %{id: 301, operation_ref: nil, initiator_key: nil, ticket_ids: [initial_ticket]}
    changed = %{initial | ticket_ids: [later_ticket]}

    assert {:ok, {first, replay, retry}} =
             Repo.transact(fn ->
               with {:ok, first} <-
                      CMS.Logs.record_batch(
                        community.id,
                        [initial],
                        %{job_id: 42, attempt: 1, outcome: "failed"},
                        "failed",
                        5
                      ),
                    {:ok, replay} <-
                      CMS.Logs.record_batch(
                        community.id,
                        [changed],
                        %{job_id: 42, attempt: 1, outcome: "failed"},
                        "failed",
                        6
                      ),
                    {:ok, retry} <-
                      CMS.Logs.record_batch(
                        community.id,
                        [changed],
                        %{job_id: 42, attempt: 2, outcome: "failed"},
                        "failed",
                        7
                      ) do
                 {:ok, {first, replay, retry}}
               end
             end)

    assert first == replay
    refute first.event_id == retry.event_id

    assert Repo.get_by!(Observer.Diagnostics.Model.Input, event_id: first.event_id).ticket_id ==
             initial_ticket

    assert Repo.get_by!(Observer.Diagnostics.Model.Input, event_id: retry.event_id).ticket_id ==
             later_ticket
  end

  test "同秒事件分页按完整排序键继续，日统计与原始条数一致" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    time = DateTime.utc_now() |> DateTime.add(-60, :second) |> DateTime.truncate(:second)

    for _ <- 1..51 do
      {:ok, _} =
        Observer.diagnostic_record(%{
          community_id: community.id,
          occurred_at: time,
          component: "command",
          event: "command.completed",
          level: "info",
          outcome: "committed"
        })
    end

    {:ok, scope} = CMS.community_passport_scope(owner, community)
    {:ok, first} = CMS.logs_read(community, owner, :list, %{}, scope)
    {:ok, second} = CMS.logs_read(community, owner, :list, %{cursor: first.end_cursor}, scope)
    assert length(first.entries) == 50
    assert length(second.entries) == 1
    assert length(Enum.uniq_by(first.entries ++ second.entries, & &1.event_id)) == 51

    {:ok, %{buckets: buckets, retained_after: retained_after}} =
      CMS.logs_read(community, owner, :stats, %{}, scope)

    assert Enum.sum(Enum.map(buckets, & &1.info)) == 51
    assert %DateTime{} = retained_after
  end

  test "多人合批时用户与 Ticket 必须匹配同一输入" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)

    {:ok, event} =
      Observer.diagnostic_record(%{
        community_id: community.id,
        component: "ticket_projection",
        event: "projection.completed",
        level: "info",
        outcome: "committed"
      })

    t7 = Ecto.UUID.generate()
    t8 = Ecto.UUID.generate()

    for {key, ticket, change} <- [{"alice", t7, 1}, {"bob", t8, 2}] do
      Repo.insert!(%Observer.Diagnostics.Model.Input{
        community_id: community.id,
        event_id: event.event_id,
        initiator_key: key,
        ticket_id: ticket,
        change_id: change
      })
    end

    assert [matched] =
             Repo.all(
               Observer.Diagnostics.Query.scoped(community.id, %{
                 initiator_key: "alice",
                 ticket_id: t7
               })
             )

    assert matched.event_id == event.event_id

    assert [] ==
             Repo.all(
               Observer.Diagnostics.Query.scoped(community.id, %{
                 initiator_key: "alice",
                 ticket_id: t8
               })
             )
  end

  test "事务回滚撤销成功事件，随后保留无 operation_ref 的失败事件" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    Logger.metadata(http_request_id: "receipt-test-request", community_id: community.id)
    on_exit(fn -> Logger.reset_metadata() end)
    command_id = Ecto.UUID.generate()
    key = Integer.to_string(owner.id)

    assert {:error, :forced} =
             Repo.transaction(fn ->
               {:ok, event} =
                 CMS.Logs.CommandEvents.record(
                   key,
                   command_id,
                   Ecto.UUID.generate(),
                   "committed"
                 )

               send(self(), {:rolled_back_event, event.event_id})
               Repo.rollback(:forced)
             end)

    assert_receive {:rolled_back_event, event_id}
    assert is_nil(Repo.get(Event, event_id))
    assert {:ok, failed} = CMS.Logs.CommandEvents.record(key, command_id, nil, "rolled_back")
    assert failed.command_id == command_id
    assert failed.initiator_key == key
    assert is_nil(failed.operation_ref)
  end

  test "同一事件重投保持原记录，清理只删除过期事件" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    old = DateTime.utc_now() |> DateTime.add(-40, :day) |> DateTime.truncate(:second)

    attrs = %{
      event_id: Ecto.UUID.generate(),
      community_id: community.id,
      occurred_at: old,
      component: "command",
      event: "command.failed",
      level: "error",
      outcome: "rolled_back",
      initiator_key: Integer.to_string(owner.id),
      command_id: Ecto.UUID.generate()
    }

    assert {:ok, first} = Observer.diagnostic_record(attrs)

    assert {:ok, duplicate} =
             Repo.transact(fn ->
               with {:ok, event} <-
                      Observer.diagnostic_record(Map.put(attrs, :outcome, "recovered")) do
                 assert Repo.get(Event, event.event_id) == first
                 {:ok, event}
               end
             end)

    assert first == duplicate
    assert is_nil(first.operation_ref)

    current = %{
      attrs
      | event_id: Ecto.UUID.generate(),
        occurred_at: DateTime.utc_now() |> DateTime.truncate(:second)
    }

    assert {:ok, retained} = Observer.diagnostic_record(current)
    audit_at = DateTime.utc_now() |> DateTime.add(-35, :day) |> DateTime.truncate(:second)

    audit =
      Repo.insert!(%Observer.Diagnostics.Model.ReadAudit{
        community_id: community.id,
        actor_id: owner.id,
        action: "list",
        outcome: "allowed",
        occurred_at: audit_at
      })

    event_cutoff = DateTime.utc_now() |> DateTime.add(-30, :day)
    audit_cutoff = DateTime.utc_now() |> DateTime.add(-45, :day)

    assert {:ok, %{events: _count, audits: _audits}} =
             Observer.diagnostics_prune(event_cutoff, audit_cutoff, 1000)

    assert is_nil(Repo.get(Event, first.event_id))
    assert Repo.get(Event, retained.event_id)
    assert Repo.get(Observer.Diagnostics.Model.ReadAudit, audit.event_id)

    assert {:ok, _} = Observer.diagnostics_prune(event_cutoff, event_cutoff, 1000)
    refute Repo.get(Observer.Diagnostics.Model.ReadAudit, audit.event_id)
  end
end
