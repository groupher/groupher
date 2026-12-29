defmodule GroupherServer.Test.Monitor.API.WorkflowTest do
  use GroupherServer.TestMate, async: false
  import Ecto.Query
  alias GroupherServer.{Auth, CMS, Monitor, Passport}
  alias Auth.Actor
  alias Monitor.API.Model.Request

  setup do
    {:ok, owner} = db_insert(:user)
    {:ok, platform} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, other} = mock_community(owner)
    {:ok, facts} = CMS.community_passport_scope(owner, community)

    Repo.insert!(%Passport.Model.GlobalPassport{
      user_id: platform.id,
      permissions: %{"api.monitor.platform.read" => true}
    })

    {:ok, global} = Passport.global_scope(platform)
    now = DateTime.utc_now(:second)
    opts = %{record_type: :requests, after: DateTime.add(now, -60), before: DateTime.add(now, 60)}

    %{
      range: {:community, community.id},
      actor: %Actor{user: owner},
      facts: facts,
      platform: %Actor{user: platform},
      global: global,
      community: community,
      other: other,
      opts: opts,
      now: now
    }
  end

  test "稳定身份、完整执行摘要、独立决定及双向关联", ctx do
    id =
      record(ctx.community.id, ctx.now, %{
        execution_status: "partial_failed",
        execution_error_count: 1,
        execution_error_classes: ["application"],
        root_field_count: 3,
        operation_type: "mixed",
        access_complete: true
      })

    for _ <- 1..3, do: decision(id, ctx.community.id)
    assert {:ok, %{entries: [row], total: 1}} = page(ctx)
    assert row.record_id == id
    assert row.execution_status == "partial_failed"

    assert {:ok,
            %{record: %{record_id: ^id}, related_decisions: %{total: 3, entries: [event | _]}}} =
             detail(ctx, :requests, id)

    assert event.record_type == :decisions

    assert {:ok, %{related_request: %{record_id: ^id}, record: %{stage: "field_authorization"}}} =
             detail(ctx, :decisions, event.record_id)

    assert {:error, :permission_denied} =
             Monitor.api_observation(ctx.range, ctx.platform, ctx.global, %{
               record_type: :requests,
               record_id: id
             })
  end

  test "混合或其他社区请求不可借一条可见决定读取，也不返回隐藏数量", ctx do
    id = record(nil, ctx.now)
    visible = decision(id, ctx.community.id)
    decision(id, ctx.other.id)
    decision(id, nil)
    assert {:error, :api_record_not_found} = detail(ctx, :requests, id)

    assert {:ok, %{record: %{request_id: ^id}, related_request: nil, related_decisions: nil}} =
             detail(ctx, :decisions, to_string(visible.id))

    assert {:ok, %{total: 1}} = page(ctx, %{record_type: :decisions})

    assert {:ok, %{total: 3}} =
             Monitor.page_api_observations(:global, ctx.platform, ctx.global, %{
               ctx.opts
               | record_type: :decisions
             })

    assert {:error, :api_record_not_found} = detail(ctx, :decisions, "999999999")
  end

  test "同时间稳定分页、筛选绑定及删除引起的集合失效", ctx do
    ids = for _ <- 1..4, do: record(ctx.community.id, ctx.now)

    assert {:ok,
            %{
              entries: [a, b],
              end_cursor: cursor,
              snapshot_token: token,
              total: 4,
              has_next_page: true
            }} = page(ctx, %{first: 2})

    assert {:ok, %{entries: [c, d], has_next_page: false, total: 4}} =
             page(ctx, %{first: 2, cursor: cursor})

    assert Enum.sort([a.record_id, b.record_id, c.record_id, d.record_id]) == Enum.sort(ids)
    assert {:error, :invalid_api_snapshot} = page(ctx, %{cursor: cursor, status: 500})
    Repo.delete_all(from(r in Request, where: r.request_id == ^a.record_id))
    assert {:error, :api_snapshot_changed} = page(ctx, %{cursor: cursor})
    assert {:error, :api_snapshot_changed} = page(ctx, %{snapshot_token: token})
  end

  test "同一集合内排序值变化也使旧快照失效", ctx do
    id = record(ctx.community.id, ctx.now)
    assert {:ok, %{snapshot_token: token}} = page(ctx, %{sort: :slowest})

    {1, _} =
      Repo.update_all(from(r in Request, where: r.request_id == ^id), set: [duration_ms: 999])

    assert {:error, :api_snapshot_changed} = page(ctx, %{sort: :slowest, snapshot_token: token})
  end

  test "首次加载后补齐旧预留不能挤入旧集合", ctx do
    record(ctx.community.id, ctx.now)
    id = Ecto.UUID.generate()

    attrs = %{
      request_id: id,
      credential_id: 999,
      community_ids: [ctx.community.id],
      occurred_at: ctx.now
    }

    assert {:ok, :pass} = Monitor.reserve_api_request(attrs)
    assert {:ok, %{total: 1, snapshot_token: token}} = page(ctx)

    assert {:ok, :pass} =
             Monitor.complete_api_request(
               Map.merge(attrs, %{community_id: ctx.community.id, status: 200, duration_ms: 0})
             )

    # 秒精度完成时间可能仍在原边界内，此时必须明确失效，不能静默加入。
    result = page(ctx, %{snapshot_token: token})
    assert match?({:error, :api_snapshot_changed}, result) or match?({:ok, %{total: 1}}, result)
    assert {:ok, %{total: 2}} = page(ctx)
  end

  test "HTTP、执行、耗时、操作与阶段分别筛选，缺失耗时排最后且 0 有效", ctx do
    a =
      record(ctx.community.id, ctx.now, %{
        duration_ms: 0,
        execution_status: "partial_failed",
        operation_type: "mixed"
      })

    b =
      record(ctx.community.id, ctx.now, %{
        duration_ms: 900,
        status: 503,
        execution_status: "unknown"
      })

    record(ctx.community.id, ctx.now, %{duration_ms: nil})

    assert {:ok, %{total: 1, entries: [%{record_id: ^a}]}} =
             page(ctx, %{
               max_duration_ms: 0,
               execution_status: "partial_failed",
               operation_type: "mixed"
             })

    assert {:ok, %{entries: [%{record_id: ^b}], end_cursor: cursor}} =
             page(ctx, %{sort: :slowest, first: 1})

    assert {:ok, %{entries: [%{record_id: ^a}], end_cursor: cursor}} =
             page(ctx, %{sort: :slowest, first: 1, cursor: cursor})

    assert {:ok, %{entries: [%{duration_ms: nil}]}} =
             page(ctx, %{sort: :slowest, first: 1, cursor: cursor})

    event = decision(a, ctx.community.id)

    decision(a, ctx.community.id, %{stage: "operation_admission", result: "deny", reason: "batch"})

    assert {:ok, %{total: 1, entries: [%{record_id: event_id}]}} =
             page(ctx, %{
               record_type: :decisions,
               stage: "field_authorization",
               action: "analysis.web.read",
               result: "allow"
             })

    assert event_id == to_string(event.id)

    for invalid <- [
          %{record_type: :decisions, sort: :fastest},
          %{status: 99},
          %{min_duration_ms: 2, max_duration_ms: 1},
          %{stage: "field_authorization"}
        ] do
      assert {:error, :invalid_api_filter} = page(ctx, invalid)
    end
  end

  test "用户与凭据筛选要求独立授权，不因 API 来源权限而开放身份检索", ctx do
    assert {:error, :permission_denied} =
             Monitor.page_api_observations(
               :global,
               ctx.platform,
               ctx.global,
               Map.put(ctx.opts, :login, "someone")
             )

    assert {:error, :permission_denied} = page(ctx, %{credential_id: 9_999_999})
  end

  test "无界或超出数据库整数范围的身份在查询前被拒绝", ctx do
    assert {:error, :invalid_api_filter} = page(ctx, %{credential_id: 9_223_372_036_854_775_808})
    assert {:error, :api_record_not_found} = detail(ctx, :decisions, "9223372036854775808")
    assert {:error, :api_record_not_found} = detail(ctx, :decisions, String.duplicate("9", 1000))
    assert {:error, :api_record_not_found} = detail(ctx, :decisions, %{})
  end

  test "完成时间早于截止但事务迟提交时，旧快照明确失效", ctx do
    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
      id = Ecto.UUID.generate()
      parent = self()

      task =
        Task.async(fn ->
          :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo, sandbox: false)

          try do
            Repo.transaction(fn ->
              assert {:ok, :pass} =
                       Monitor.record_api_request(%{
                         request_id: id,
                         occurred_at: DateTime.add(ctx.now, -30),
                         status: 200,
                         duration_ms: 1
                       })

              send(parent, {:inserted, self()})

              receive do
                :commit -> :ok
              end
            end)
          after
            Ecto.Adapters.SQL.Sandbox.checkin(Repo)
          end
        end)

      try do
        assert_receive {:inserted, pid}, 5000
        options = Map.put(ctx.opts, :request_id, id)

        assert {:ok, %{total: 0, snapshot_token: token}} =
                 Monitor.page_api_observations(:global, ctx.platform, ctx.global, options)

        send(pid, :commit)
        assert {:ok, :ok} = Task.await(task)

        assert {:error, :api_snapshot_changed} =
                 Monitor.page_api_observations(
                   :global,
                   ctx.platform,
                   ctx.global,
                   Map.put(options, :snapshot_token, token)
                 )

        assert {:ok, %{total: 1}} =
                 Monitor.page_api_observations(:global, ctx.platform, ctx.global, options)
      after
        if Process.alive?(task.pid), do: Task.shutdown(task, :brutal_kill)
        Repo.delete_all(from(r in Request, where: r.request_id == ^id))
      end
    end)
  end

  test "凭据管理范围独立确认，API 平台读取者不能任意筛选他人的凭据", ctx do
    {:ok, %{credential: credential}} =
      Auth.create_credential(
        ctx.actor.user,
        %{
          mode: :api,
          name: "query-scope",
          expires_at: DateTime.add(ctx.now, 3600),
          grants: [%{community: ctx.community.slug, permissions: %{"analysis.web.read" => true}}]
        },
        ["analysis.web.read"]
      )

    attrs = %{
      request_id: Ecto.UUID.generate(),
      credential_id: credential.id,
      community_ids: [ctx.community.id],
      occurred_at: ctx.now
    }

    assert {:ok, :pass} = Monitor.reserve_api_request(attrs)

    assert {:ok, :pass} =
             Monitor.complete_api_request(
               Map.merge(attrs, %{community_id: ctx.community.id, status: 200, duration_ms: 1})
             )

    assert {:ok, %{total: 1}} = page(ctx, %{credential_id: credential.id})
    assert {:ok, %{total: 1}} = page(ctx, %{login: ctx.actor.user.login})

    assert {:error, :permission_denied} =
             Monitor.page_api_observations(
               :global,
               ctx.platform,
               ctx.global,
               Map.put(ctx.opts, :credential_id, credential.id)
             )
  end

  defp page(ctx, overrides \\ %{}) do
    Monitor.page_api_observations(ctx.range, ctx.actor, ctx.facts, Map.merge(ctx.opts, overrides))
  end

  defp detail(ctx, type, id) do
    Monitor.api_observation(ctx.range, ctx.actor, ctx.facts, %{record_type: type, record_id: id})
  end

  defp record(community, at, extra \\ %{}) do
    id = Ecto.UUID.generate()

    attrs =
      Map.merge(
        %{
          request_id: id,
          community_id: community,
          occurred_at: at,
          status: 200,
          duration_ms: 342
        },
        extra
      )

    if is_nil(attrs.duration_ms) do
      Repo.insert!(
        struct!(Request, Map.put(attrs, :environment, Monitor.Findings.Window.environment()))
      )
    else
      assert {:ok, :pass} = Monitor.record_api_request(attrs)
    end

    id
  end

  defp decision(id, community, extra \\ %{}) do
    {:ok, event} =
      Monitor.record_credential_access(
        Map.merge(
          %{
            request_id: id,
            community_id: community,
            mode: :api,
            credential_id: 9001,
            type: :manual,
            transport: :http,
            stage: "field_authorization",
            action: "analysis.web.read",
            result: "allow",
            reason: "ok"
          },
          extra
        )
      )

    event
  end
end
