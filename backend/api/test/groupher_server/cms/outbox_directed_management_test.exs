defmodule GroupherServer.Test.CMS.Outbox.DirectedManagementTest do
  @moduledoc """
  在隔离的管理事务中核对原始失败状态、授权及冷却边界。

      浏览器会话 -> root -> 领域权限 -> 原意图锁 -> 只读诊断
  """

  use GroupherServer.TestMate, async: false
  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Passport, PublicCache}
  alias Accounts.Profiles.BrowserSessions
  alias CMS.Outbox.Event
  alias Passport.Model.GlobalPassport
  alias PublicCache.Model.Invalidation

  setup do
    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})
    {:ok, user} = db_insert(:user)
    {:ok, site} = mock_community(user)
    root = Repo.insert!(%GlobalPassport{user_id: user.id, is_root: true})
    {:ok, session} = BrowserSessions.create(user)

    principal = %{
      user_id: user.id,
      session_ref: session.browser_session_ref,
      token: session.access_token
    }

    for {key, value} <- [
          {:directed_management_grants,
           %{
             {:press, :inspect} => [user.id],
             {:press, :retry} => [user.id],
             {:public_cache, :inspect} => [user.id]
           }},
          {PublicCache.Cloudflare,
           [
             zone_id: "fixture-zone",
             api_token: "fixture",
             req_options: [plug: {Req.Test, __MODULE__}]
           ]}
        ] do
      previous = Application.fetch_env(:groupher_server, key)
      Application.put_env(:groupher_server, key, value)

      on_exit(fn ->
        case previous do
          {:ok, old} -> Application.put_env(:groupher_server, key, old)
          :error -> Application.delete_env(:groupher_server, key)
        end
      end)
    end

    previous = System.get_env("PRESS_INTERNAL_URL")
    System.put_env("PRESS_INTERNAL_URL", "https://press.invalid")

    on_exit(fn ->
      if previous do
        System.put_env("PRESS_INTERNAL_URL", previous)
      else
        System.delete_env("PRESS_INTERNAL_URL")
      end
    end)

    %{site: site, principal: principal, root: root}
  end

  test "冻结配置失效只读诊断，权限变更后立即拒绝，未登记领域关闭", ctx do
    {:ok, event} =
      Repo.transact_result(fn ->
        CMS.Press.handoff_invalidation(ctx.site, Ecto.UUID.generate())
      end)

    assert {:error, _} =
             CMS.Outbox.execute(event.id, fn _ -> {:error, :press_outcome_unknown} end)

    row = Repo.get!(Event, event.id)
    assert is_binary(row.locked_by)

    assert {:ok, %{status: :frozen, generation: 1, id: id}} =
             state(:press, event.id, ctx.principal)

    assert id == event.id
    assert {:error, :unauthorized} = state(:asset, event.id, ctx.principal)

    assert {:error, :unauthorized} =
             state(:press, event.id, %{ctx.principal | token: "not-valid"})

    assert {:error, :unauthorized} =
             state(:press, event.id, %{ctx.principal | user_id: ctx.root.user_id + 1})

    revoked = Repo.update!(Ecto.Changeset.change(ctx.root, is_root: false))
    assert {:error, :unauthorized} = state(:press, event.id, ctx.principal)
    Repo.update!(Ecto.Changeset.change(revoked, is_root: true))
    {:ok, _} = BrowserSessions.revoke_current(ctx.principal.session_ref)
    assert {:error, :unauthorized} = state(:press, event.id, ctx.principal)
    assert Repo.get!(Event, event.id) == row
  end

  test "管理重投只登记当前明确失败，原操作重放核对身份和原因", ctx do
    {:ok, event} =
      Repo.transact_result(fn ->
        CMS.Press.handoff_invalidation(ctx.site, Ecto.UUID.generate())
      end)

    assert {:error, _} =
             CMS.Outbox.execute(event.id, fn _ -> {:error, :press_invalidation_auth_failed} end,
               on_error: :fail
             )

    jobs = from(j in Oban.Job, where: j.args["event_id"] == ^event.id)
    Repo.delete_all(jobs)

    request = %{
      owner: :press,
      event_id: event.id,
      generation: 1,
      operation_ref: Ecto.UUID.generate(),
      reason: :credentials_restored
    }

    original = Application.get_env(:groupher_server, :env)
    Application.put_env(:groupher_server, :env, :dev)

    try do
      assert {:ok, %{status: :recoverable}} = state(:press, event.id, ctx.principal)

      assert {:error, :unauthorized} =
               CMS.retry_directed_event(request, %{ctx.principal | token: "invalid"})

      assert {:error, :outbox_recovery_stale_generation} =
               CMS.retry_directed_event(%{request | generation: 2}, ctx.principal)

      assert {:ok, %{outcome: :requeued}} = CMS.retry_directed_event(request, ctx.principal)

      assert {:ok, %{outcome: :already_retried}} =
               CMS.retry_directed_event(request, ctx.principal)

      assert {:error, :recovery_conflict} =
               CMS.retry_directed_event(
                 %{request | reason: :configuration_restored},
                 ctx.principal
               )

      assert Repo.aggregate(jobs, :count) == 1
      audit = Repo.get_by!(CMS.Outbox.Retry, event_id: event.id, failure_generation: 1)
      assert audit.actor_id == ctx.root.user_id
      assert audit.retry_operation_ref == request.operation_ref
      assert audit.original_operation_ref == event.operation_ref
    after
      Application.put_env(:groupher_server, :env, original)
    end
  end

  test "冷却结束后重验真实社区和冻结地址，未知受理继续冻结", ctx do
    Req.Test.expect(__MODULE__, fn conn ->
      conn
      |> Plug.Conn.put_resp_header("retry-after", "30")
      |> Plug.Conn.resp(429, ~s({"success":false}))
    end)

    row = cache_intent(ctx.site)
    assert {:ok, :pass} = PublicCache.deliver(row.id, Ecto.UUID.generate(), 1, 1)
    failed = Repo.get!(Invalidation, row.id)
    assert failed.status == :dead
    assert failed.last_error_code == "cloudflare_rate_limited"
    assert DateTime.diff(failed.available_at, failed.updated_at) in 31..35

    Repo.delete_all(from(j in Oban.Job, where: j.args["invalidation_id"] == ^row.id))
    assert {:ok, %{status: :blocked}} = state(:public_cache, row.id, ctx.principal)

    due = Repo.update!(Ecto.Changeset.change(failed, available_at: DateTime.utc_now(:second)))

    assert {:ok, %{status: :recoverable, generation: 1}} =
             state(:public_cache, row.id, ctx.principal)

    previous = Application.fetch_env!(:groupher_server, PublicCache.Cloudflare)

    Application.put_env(
      :groupher_server,
      PublicCache.Cloudflare,
      Keyword.put(previous, :zone_id, "other")
    )

    assert {:ok, %{status: :blocked}} = state(:public_cache, row.id, ctx.principal)
    Application.put_env(:groupher_server, PublicCache.Cloudflare, previous)
    assert Repo.get!(Invalidation, row.id) == due

    Req.Test.expect(__MODULE__, fn conn -> Plug.Conn.resp(conn, 503, ~s({"success":false})) end)
    unknown = cache_intent(ctx.site)
    assert {:ok, :pass} = PublicCache.deliver(unknown.id, Ecto.UUID.generate(), 1, 3)

    assert {:ok, %{status: :frozen, generation: 1}} =
             state(:public_cache, unknown.id, ctx.principal)

    assert %{status: :dead, locked_by: lock} = Repo.get!(Invalidation, unknown.id)
    assert is_binary(lock)
    Req.Test.verify!(__MODULE__)
  end

  defp cache_intent(site) do
    {:ok, row} =
      Repo.transact_result(fn ->
        PublicCache.handoff(
          :community_presentation_changed,
          %{id: site.id, community: site.slug},
          Ecto.UUID.generate()
        )
      end)

    row
  end

  defp state(:public_cache, id, principal) do
    Repo.transact_result(fn -> PublicCache.directed_recovery_state(id, principal) end)
  end

  defp state(owner, id, principal) do
    Repo.transact_result(fn -> CMS.directed_recovery_state(owner, id, principal) end)
  end
end
