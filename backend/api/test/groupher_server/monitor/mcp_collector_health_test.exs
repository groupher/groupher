defmodule GroupherServer.Test.Monitor.McpCollectorHealthTest do
  use GroupherServer.TestMate, async: false
  import Ecto.Query
  alias GroupherServer.{CMS, Monitor}
  alias Monitor.{Collection, SourceHealth}

  setup do
    saved = Application.fetch_env(:groupher_server, :monitor_environment)

    Application.put_env(
      :groupher_server,
      :monitor_environment,
      "mcp-collector-" <> Ecto.UUID.generate()
    )

    on_exit(fn ->
      case saved do
        {:ok, value} -> Application.put_env(:groupher_server, :monitor_environment, value)
        :error -> Application.delete_env(:groupher_server, :monitor_environment)
      end
    end)

    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    %{community: community}
  end

  test "可信有效摘要活动按社区记录，外层事务不提前报告提交成功", ctx do
    assert {:ok, {:ok, :pass}} =
             Repo.transaction(fn ->
               assert Repo.in_transaction?()
               Monitor.mcp_call_record(attrs(ctx.community))
             end)

    assert {:ok, %{activity: 1, succeeded: 0, failed: 0}} =
             Collection.snapshot(:mcp, {:community, ctx.community.id})
  end

  test "无效摘要不能用自报目标污染社区，未知失败只向社区传播资格时间", ctx do
    invalid = Map.put(attrs(ctx.community), :tool, "unrecognized-tool")
    assert {:error, %Ecto.Changeset{}} = Monitor.mcp_call_record(invalid)
    assert {:ok, local} = Collection.snapshot(:mcp, {:community, ctx.community.id})
    refute local.state == :observed

    assert {:ok, %{failed: 1, last_unattributed_failure_at: %DateTime{}}} =
             Collection.snapshot(:mcp, :global)

    assert {:ok, report} = SourceHealth.read(:mcp, {:community, ctx.community.id})
    assert %DateTime{} = report.attribution_failure_at
    refute Map.has_key?(report.local, :unattributed)
    assert (report.local[:failed] || 0) == 0
    assert {:ok, access} = SourceHealth.read(:access, {:community, ctx.community.id}, :api)
    assert access.attribution_failure_at == nil
  end

  test "数据库真实异常独立报告当前可信范围，异常语义保持原样", ctx do
    assert_raise Postgrex.Error, fn ->
      Repo.transaction(fn ->
        assert_raise Postgrex.Error, fn ->
          Repo.one!(
            from(c in CMS.Model.Community,
              where: c.id == ^ctx.community.id,
              select: fragment("? / ?", ^1, ^0)
            )
          )
        end

        Monitor.mcp_call_record(attrs(ctx.community))
      end)
    end

    assert {:ok, %{failed: 1, failures: %{mcp_database_unavailable: 1}}} =
             Collection.snapshot(:mcp, {:community, ctx.community.id})

    assert {:ok, global} = Collection.snapshot(:mcp, :global)
    assert is_nil(global[:last_unattributed_failure_at])
  end

  defp attrs(community) do
    %{
      call_id: Ecto.UUID.generate(),
      request_id: Ecto.UUID.generate(),
      tool: "community_analysis_pages",
      occurred_at: DateTime.utc_now(),
      duration_ms: 1,
      result: "success",
      transport: "http",
      community_id: community.id,
      community_slug: community.slug,
      summary: %{"days" => 7, "dimension" => "PATH"}
    }
  end
end
