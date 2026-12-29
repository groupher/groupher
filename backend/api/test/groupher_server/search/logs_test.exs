defmodule GroupherServer.Search.LogsTest do
  @moduledoc "日志搜索使用真实授权、社区归属、事件和审计。"
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{CMS, Monitor, Passport, Performance, Repo, Search}
  alias Monitor.Logs.Model.ReadAudit
  alias Performance.SqlCapture
  alias Helper.ORM.Pagi.Config

  defmodule Alternate do
    @moduledoc "在领域读取边界替换日志存储并控制发现与执行之间的时序。"
    alias GroupherServer.Monitor
    alias Helper.ORM.Pagi.Page

    defdelegate search_resources(), to: Monitor
    defdelegate audit_denied(ctx, reason), to: Monitor

    def search_capabilities(ctx) do
      result = Monitor.search_capabilities(ctx)
      Process.get(:after_discovery, fn -> :ok end).()
      result
    end

    def search(query, ctx, params) do
      Monitor.Logs.Search.search(query, ctx, params, fn range, _, _, _ ->
        send(self(), {:read, range})

        {:ok,
         %Page.Cursor{
           entries: [],
           has_next_page: false,
           has_previous_page: false,
           start_cursor: nil,
           end_cursor: nil
         }}
      end)
    end
  end

  @config %{Config.default() | api: :cursor, default_size: 50, max_size: 50, revision: 3}

  setup do
    {:ok, owner} = db_insert(:user)
    {:ok, stranger} = db_insert(:user)
    {:ok, platform} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, other} = mock_community(stranger)

    Repo.insert!(%Passport.Model.GlobalPassport{
      user_id: platform.id,
      permissions: %{"logger.platform.read" => true}
    })

    {:ok, registry} = Search.registry([Monitor])

    ctx = %Search.Ctx{
      registry: registry,
      entry: {:monitor, @config},
      purpose: :monitor,
      actor: owner.id,
      monitor_scope: {:community, community.ref},
      communities: [community.ref, other.ref]
    }

    token = Ecto.UUID.generate()
    now = DateTime.add(DateTime.utc_now(:second), -90, :second)

    events =
      for site <- [community, community, other] do
        {:ok, event} =
          Monitor.record_log(%{
            community_id: site.id,
            component: "command",
            event: token,
            level: "info",
            duration_ms: 12,
            outcome: "completed",
            occurred_at: now
          })

        event.event_id
      end

    input = %{"version" => 1, "sources" => [%{"resource" => "log"}], "text" => token}

    %{
      ctx: ctx,
      platform: platform,
      community: community,
      other: other,
      input: input,
      events: events
    }
  end

  test "同时间事件按稳定键续页，授权范围和审计互相独立", fixture do
    %{ctx: ctx, input: input, events: [one, two, _], community: community} = fixture
    assert {:ok, %{log: [%{community: ref}]}} = Search.capabilities(ctx)
    assert ref == community.ref

    {{:ok, %{entries: [first], end_cursor: cursor, has_next_page: true}}, evidence} =
      SqlCapture.capture(to_string(ctx.actor), "logs", fn ->
        Search.run(input, ctx, %{cursor: %{first: 1, config_revision: 3}})
      end)

    counts = SqlCapture.counts(evidence.queries)
    IO.inspect({counts["sql-count"], counts["query-us"]}, label: "S3.3")
    assert counts["sql-count"] == 10

    refute Enum.any?(
             evidence.queries,
             &(&1.source in ["community_dashboards", "community_lifecycles"])
           )

    assert Enum.count(evidence.queries, &(&1.source == "log_events")) == 1
    assert Enum.count(evidence.queries, &(&1.source == "log_read_audits")) == 1
    IO.inspect(Enum.frequencies_by(evidence.queries, & &1.source), label: "S3.3 SQL")

    assert {:ok, %{entries: [second], has_next_page: false}} =
             Search.run(input, ctx, %{cursor: %{first: 1, after: cursor, config_revision: 3}})

    assert [first.event_id, second.event_id] == Enum.sort([one, two], :desc)
    assert first.community_id == community.id
    refute Map.has_key?(first, :initiator_key)
    assert outcomes(ctx.actor) == ["allowed", "allowed"]

    assert {:error, :capability_unavailable} =
             Search.run(Map.put(input, "communities", ctx.communities), ctx, nil)

    assert {:error, :capability_unavailable} =
             Search.run(input, %{ctx | monitor_scope: {:community, fixture.other.ref}}, nil)

    assert {:error, :capability_unavailable} = Search.run(input, %{ctx | monitor_scope: nil}, nil)
    assert Enum.frequencies(outcomes(ctx.actor)) == %{"allowed" => 2, "denied" => 3}
  end

  test "替换存储时保留同一入口和审计，发现后撤权不读存储", fixture do
    %{ctx: ctx, input: input, platform: platform, community: community} = fixture
    {:ok, registry} = Search.registry([Alternate])
    ctx = %{ctx | registry: registry}
    assert {:ok, %{entries: []}} = Search.run(input, ctx, nil)
    assert_received {:read, id}
    assert id == community.id
    assert outcomes(ctx.actor) == ["allowed"]

    global = %{ctx | actor: platform.id, monitor_scope: :global}

    Process.put(:after_discovery, fn ->
      assert {1, _} =
               Repo.delete_all(
                 from(p in Passport.Model.GlobalPassport, where: p.user_id == ^platform.id)
               )
    end)

    assert {:error, :permission_denied} = Search.run(input, global, nil)
    refute_received {:read, _}
    assert outcomes(platform.id) == ["denied"]
  end

  test "平台日志只允许指定权限，撤销后重新发现", %{ctx: ctx, platform: platform, input: input, events: events} do
    global = %{ctx | actor: platform.id, monitor_scope: :global}
    assert {:ok, %{entries: found}} = Search.run(input, global, nil)
    assert MapSet.new(found, & &1.event_id) == MapSet.new(events)

    assert {:error, :capability_unavailable} =
             Search.run(Map.put(input, "communities", ctx.communities), global, nil)

    assert {:error, :capability_unavailable} =
             Search.run(input, %{ctx | monitor_scope: :global}, nil)

    assert {1, _} =
             Repo.delete_all(
               from(p in Passport.Model.GlobalPassport, where: p.user_id == ^platform.id)
             )

    assert {:error, :capability_unavailable} = Search.run(input, global, nil)
    assert Enum.frequencies(outcomes(platform.id)) == %{"allowed" => 1, "denied" => 2}
  end

  test "全局建议不访问日志表，非法字段整单拒绝", %{ctx: ctx, input: input} do
    global = %{ctx | entry: :global, purpose: :global_search}

    {{:error, :capability_unavailable}, evidence} =
      SqlCapture.capture(to_string(ctx.actor), "logs", fn ->
        Search.suggest(input, global)
      end)

    refute Enum.any?(evidence.queries, &(&1.source == "log_events"))
    assert outcomes(ctx.actor) == ["denied"]
    filter = %{"field" => "initiator_key", "op" => "contains", "value" => "1"}
    bad = put_in(input, ["sources", Access.at(0), "filter"], filter)
    assert {:error, :invalid_filter} = Search.run(bad, ctx, nil)
    assert outcomes(ctx.actor) == ["denied", "denied"]
  end

  test "日志授权只允许真实角色和当前用途，拒绝旧游标", fixture do
    %{ctx: ctx, input: input, platform: platform, community: community} = fixture
    {:ok, admin} = db_insert(:user)

    Repo.insert!(
      CMS.Model.CommunityAdmin.changeset(
        %CMS.Model.CommunityAdmin{},
        %{
          community_id: community.id,
          user_id: admin.id,
          permissions: %{"logger.read" => true},
          is_lord: false
        }
      )
    )

    authorized = %{ctx | actor: admin.id}

    assert {:ok, %{entries: [_], end_cursor: cursor}} =
             Search.run(input, authorized, %{cursor: %{first: 1, config_revision: 3}})

    params = %{cursor: %{after: cursor, config_revision: 3}}
    assert {:error, _} = Search.run(input, ctx, params)

    assert {:error, _} =
             Search.run(input, %{ctx | actor: platform.id, monitor_scope: :global}, params)

    assert {:error, _} =
             Search.run(input, authorized, %{cursor: %{after: cursor <> "x", config_revision: 3}})

    assert {:error, :capability_unavailable} =
             Search.run(input, %{authorized | purpose: :global_search}, nil)

    assert {:error, :capability_unavailable} =
             Search.run(input, %{authorized | monitor_scope: :global}, nil)

    assert Enum.frequencies(outcomes(admin.id)) == %{"allowed" => 1, "denied" => 3}
    assert outcomes(ctx.actor) == ["invalid"]
    assert outcomes(platform.id) == ["invalid"]
  end

  defp outcomes(actor) do
    Repo.all(from(a in ReadAudit, where: a.actor_id == ^actor, select: a.outcome))
  end
end
