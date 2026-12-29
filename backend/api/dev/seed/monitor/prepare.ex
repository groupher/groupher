defmodule GroupherServer.Seed.Monitor.Prepare do
  @moduledoc "为三来源原型创建有来源标记、可重入的本地受控样本。"
  import Plug.Conn
  import Ecto.Query, only: [from: 2]
  alias GroupherServer.{Auth, CMS, Monitor, Repo}
  alias GroupherServer.Seed.Run
  alias GroupherServer.Seed.MonitorApiPlug

  def run(run, %{"alias" => name, "community" => slug}) do
    with {:ok, user, binding} <- Run.user(run, name),
         %CMS.Model.Community{} = community <- Repo.get_by(CMS.Model.Community, slug: slug),
         {:ok, permitted} <- CMS.lord_communities(user.id),
         true <- Enum.any?(permitted, &(&1.id == community.id)) do
      key = "monitor_v3:" <> slug

      case binding.raw[key] do
        nil -> prepare(user, community, binding, key)
        saved -> advance(saved, community)
      end
      |> runtime_fixture(run, community)
    else
      _ -> {:error, :local_test_monitor_owner_required}
    end
  end

  def run(_, _), do: {:error, :invalid_local_test_command}

  # 只在本run新建的隔离社区构造状态展示样本，不覆盖home或其他run。
  defp runtime_fixture({:ok, result}, run, %{slug: slug} = community) do
    owned_slug =
      "monitor-#{:crypto.hash(:sha256, run) |> Base.encode16(case: :lower) |> binary_part(0, 12)}-other"

    if slug == owned_slug do
      now = DateTime.utc_now(:second)
      {:ok, identity} = Monitor.Findings.Window.identity({:community, community.id})

      for {detector, status, evaluation} <- [
            {"command_pending", "succeeded", "valid"},
            {"api_slow_request", "running", "valid"}
          ] do
        query =
          from(s in Monitor.Findings.Model.DetectorState,
            where:
              s.environment == ^identity.environment and s.scope_key == ^identity.scope_key and
                s.detector == ^detector
          )

        state =
          Repo.one(query) ||
            struct(
              Monitor.Findings.Model.DetectorState,
              Map.merge(identity, %{detector: detector})
            )

        # 高于真实规则版本，避免并发Cron替换本run展示样本；清理时随社区删除。
        state
        |> Ecto.Changeset.change(
          detector_version: 999,
          attempt_version: 999,
          attempt_status: status,
          evaluation_status: evaluation,
          completed_until: DateTime.add(now, -7200),
          succeeded_at: DateTime.add(now, -7200),
          attempt_deadline: DateTime.add(now, -1)
        )
        |> Repo.insert_or_update!()
      end
    end

    {:ok, result}
  end

  defp runtime_fixture(error, _run, _community), do: error

  defp prepare(user, community, binding, key) do
    now = DateTime.utc_now(:second)

    with {:ok, credential} <-
           Auth.create_credential(
             user,
             %{
               mode: :api,
               name: "Monitor V3 controlled fixture",
               expires_at: DateTime.add(now, 3600),
               grants: [%{community: community.slug, permissions: %{"analysis.web.read" => true}}]
             },
             ["analysis.web.read"]
           ),
         {:ok, requests} <- requests(credential.token, community.slug),
         {:ok, _} <- Auth.revoke_credential(user, %{id: credential.credential.id}),
         {:ok, log} <- logs(user, community, now),
         {:ok, calls} <- mcp(user, community, now) do
      # 与真实调度步长对齐，避免 Cron 在两个确认窗口之间插入不同相位。
      stop =
        DateTime.from_unix!((div(DateTime.to_unix(DateTime.utc_now(:second)), 300) + 1) * 300)

      saved = %{
        "provenance" => "controlled-local-v1:real-Plug/Absinthe;seeded-Logs/MCP",
        "community" => community.slug,
        "request_ids" => requests,
        "event_id" => log.event_id,
        "call_ids" => calls,
        "first_until" => DateTime.to_iso8601(stop)
      }

      with {:ok, result} <- advance(saved, community),
           {:ok, _} <- store(binding, key, saved) do
        {:ok, result}
      end
    end
  end

  defp store(binding, key, saved) do
    binding
    |> Ecto.Changeset.change(raw: Map.put(binding.raw, key, saved))
    |> Repo.update()
  end

  defp requests(token, community) do
    previous = Logger.metadata()

    try do
      ids =
        Enum.map(1..30, fn _ ->
          conn =
            Plug.Test.conn(
              :post,
              "/graphql",
              Jason.encode!(%{
                query:
                  ~s|query($c:String!){a:first(community:$c) b:second(community:$c,mood:"fail") c:third(community:$c)}|,
                variables: %{c: community}
              })
            )
            |> put_req_header("content-type", "application/json")
            |> put_req_header("authorization", "Bearer " <> token)
            |> MonitorApiPlug.call(MonitorApiPlug.init([]))

          %{"data" => %{"a" => "accepted", "b" => nil, "c" => "accepted"}, "errors" => [_]} =
            Jason.decode!(conn.resp_body)

          200 = conn.status
          [id] = get_resp_header(conn, "x-request-id")
          id
        end)

      {:ok, ids}
    after
      Logger.reset_metadata(previous)
    end
  end

  defp logs(user, community, now) do
    Monitor.ticket_projection_record(
      %{
        event_id: Ecto.UUID.generate(),
        community_id: community.id,
        occurred_at: now,
        component: "ticket_projection",
        event: "ticket_projection.failed",
        level: "error",
        outcome: "failed",
        phase: "failed",
        duration_ms: 26,
        attempt: 1,
        error_code: "controlled_projection_failure",
        initiator_type: "user",
        initiator_key: Integer.to_string(user.id)
      },
      []
    )
  end

  defp mcp(user, community, now) do
    now = DateTime.from_unix!(DateTime.to_unix(now, :microsecond), :microsecond)

    ids =
      Enum.map(1..6, fn _ ->
        id = Ecto.UUID.generate()

        {:ok, :pass} =
          Monitor.mcp_call_record(%{
            call_id: id,
            request_id: Ecto.UUID.generate(),
            tool: "analysis_trend_pages",
            occurred_at: now,
            duration_ms: 12,
            result: "rejected",
            failure_stage: "parameter",
            failure_field: "days",
            error_code: "invalid_input",
            transport: "http",
            community_id: community.id,
            community_slug: community.slug,
            login: user.login,
            client: "monitor-v3-fixture",
            mcp_release: "monitor-v3-local"
          })

        id
      end)

    {:ok, ids}
  end

  defp advance(saved, community) do
    {:ok, first, 0} = DateTime.from_iso8601(saved["first_until"])
    scope = {:community, community.id}
    coverage = fn _, _ -> {:ok, :pass} end

    # 受控采集没有托管生产者水位。避免与正式 15 分钟闭窗共用修订基线，
    # 仅在重合时取下一个 5 分钟边界，重入仍由已保存的 first_until 唯一确定。
    mcp_until =
      if rem(DateTime.to_unix(first), 900) == 0, do: DateTime.add(first, 300), else: first

    with {:ok, _} <-
           Monitor.finding_scan(scope, :ticket_projection_failure, %{
             from: DateTime.add(first, -900),
             until: first,
             ingested_before: first,
             coverage: coverage
           }),
         {:ok, scan} <-
           Monitor.finding_scan(scope, :mcp_parameter_error, %{
             from: DateTime.add(mcp_until, -3600),
             until: mcp_until,
             ingested_before: mcp_until,
             coverage: coverage
           }),
         {:ok, :pass} <- verify_community_mcp(scope, scan, saved["call_ids"]),
         {:ok, _} <-
           Monitor.finding_scan(:global, :mcp_parameter_error, %{
             from: DateTime.add(mcp_until, -3600),
             until: mcp_until,
             ingested_before: mcp_until,
             coverage: coverage
           }) do
      {:ok,
       Map.put(
         saved,
         "api_confirmation_earliest_until",
         DateTime.to_iso8601(DateTime.add(first, 300))
       )}
    end
  end

  # 重入时相同窗口可能返回 stale，只有本轮调用仍在开放发现中才允许继续。
  defp verify_community_mcp(scope, %{result: result, findings: count}, calls)
       when result in [:applied, :stale] do
    with {:ok, identity} <- Monitor.Findings.Window.identity(scope) do
      query =
        from(f in Monitor.Findings.Model.Finding,
          where:
            f.environment == ^identity.environment and f.scope_key == ^identity.scope_key and
              f.source == "mcp" and f.detector == "mcp_parameter_error" and
              f.component == "community_analysis_pages" and f.reason == "days:invalid_input" and
              f.active and f.status == "open" and f.created_at <= ^DateTime.utc_now(:second) and
              fragment("? @> ?", f.evidence_refs, type(^calls, {:array, Ecto.UUID}))
        )

      if Repo.exists?(query) do
        {:ok, :pass}
      else
        {:error, {:monitor_community_mcp_missing, result, count}}
      end
    end
  end
end
