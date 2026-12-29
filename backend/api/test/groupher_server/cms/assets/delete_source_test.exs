defmodule GroupherServer.Test.CMS.Assets.DeleteSourceTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{Accounts, CMS, EventHub, Jobs, Passport, Performance, Repo}
  alias CMS.Model.{CommandReceipt, CommunityAsset}
  alias CMS.Outbox.Event
  alias EventHub.Model
  alias Performance.SqlCapture

  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"

  setup do
    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})
    scopes = Application.get_env(:groupher_server, :event_hub_live_scopes, [])
    endpoint = System.get_env("ASSETS_HUB_DELETE_ENDPOINT")

    on_exit(fn ->
      Application.put_env(:groupher_server, :event_hub_live_scopes, scopes)
      EventHub.install_registry!()

      if endpoint do
        System.put_env("ASSETS_HUB_DELETE_ENDPOINT", endpoint)
      else
        System.delete_env("ASSETS_HUB_DELETE_ENDPOINT")
      end
    end)

    {community, _, _, owner} = mock_article(:post)
    ref = Ecto.UUID.generate()

    {:ok, asset} =
      Repo.transact_result(fn ->
        CMS.Assets.Persist.register(community, %{
          url: "https://assets.invalid/#{ref}",
          size_bytes: 1,
          storage: "r2",
          storage_key: "directed/#{ref}",
          public_ref: "asset_#{ref}"
        })
      end)

    assert {:ok, _} = CMS.Assets.backfill_usage(community)
    System.put_env("ASSETS_HUB_DELETE_ENDPOINT", "https://assets.invalid")
    Application.put_env(:groupher_server, :event_hub_live_scopes, [:asset_delete])
    EventHub.install_registry!()
    %{community: community, owner: owner, asset: asset}
  end

  test "真实删除、原任务和证据同事务提交，Receipt 重放保留原身份", ctx do
    command = Ecto.UUID.generate()
    {result, sql} = SqlCapture.capture("asset", "delete", fn -> delete_asset(ctx, command) end)
    assert {:ok, asset} = result
    assert asset.status == :deleted

    IO.inspect({SqlCapture.counts(sql.queries)["sql-count"], sql.elapsedUs},
      label: "asset source SQL"
    )

    {event, source} = evidence(ctx, command)
    assert Jobs.directed_registered?(Jobs.CMSOutboxAsset, event.id)
    assert event.data["directed"] == "v1"
    assert source.occurred_at == asset.deleted_at

    assert source.payload == %{
             "asset_id" => asset.id,
             "community_id" => ctx.community.id,
             "outbox_ref" => event.id,
             "operation_ref" => event.operation_ref
           }

    assert {:ok, _} = delete_asset(ctx, command)
    assert evidence(ctx, command) == {event, source}

    assert {:ok, :registered} =
             Repo.transact_result(fn ->
               CMS.Assets.verify_delete(asset, event.operation_ref)
             end)

    System.put_env("ASSETS_HUB_DELETE_ENDPOINT", "https://other.invalid")

    assert {:error, :handoff_unverified} =
             Repo.transact_result(fn ->
               CMS.Assets.verify_delete(asset, event.operation_ref)
             end)
  end

  test "回滚或定向目标缺失时资产、事实和任务均不提交", ctx do
    command = Ecto.UUID.generate()

    assert {:error, {event_id, source_id}} =
             Repo.transact_result(fn ->
               assert {:ok, _} = delete_asset(ctx, command)
               {event, source} = evidence(ctx, command)
               {:error, {event.id, source.id}}
             end)

    refute Repo.get(Event, event_id)
    refute Repo.get(Model.Event, source_id)
    refute Repo.exists?(from(j in Oban.Job, where: j.args["event_id"] == ^event_id))
    refute Repo.get!(CommunityAsset, ctx.asset.id).deleted_at
    System.delete_env("ASSETS_HUB_DELETE_ENDPOINT")
    assert {:error, _} = delete_asset(ctx, command)
    refute Repo.get!(CommunityAsset, ctx.asset.id).deleted_at

    refute Repo.get_by(Event,
             event: "asset.provider_delete",
             resource_id: to_string(ctx.asset.id)
           )
  end

  test "关闭范围时只保留现役原意图", ctx do
    Application.put_env(:groupher_server, :event_hub_live_scopes, [])
    EventHub.install_registry!()
    command = Ecto.UUID.generate()
    assert {:ok, _} = delete_asset(ctx, command)

    event =
      Repo.get_by!(Event, event: "asset.provider_delete", resource_id: to_string(ctx.asset.id))

    refute Map.has_key?(event.data, "directed")

    refute Repo.get_by(Model.Event,
             type: "community_asset_deleted",
             operation_ref: event.operation_ref
           )
  end

  test "定向任务恢复须重验受信会话、原目标和失败代次", ctx do
    command = Ecto.UUID.generate()
    assert {:ok, _} = delete_asset(ctx, command)
    {event, source} = evidence(ctx, command)

    System.put_env("ASSETS_HUB_DELETE_ENDPOINT", "https://other.invalid")

    assert {:ok, :pass} =
             Jobs.CMSOutboxAsset.perform(%Oban.Job{
               args: %{"event_id" => event.id},
               attempt: 1,
               max_attempts: 1
             })

    assert %{status: :failed, failure_generation: 1, last_error_code: "5605"} =
             Repo.get!(Event, event.id)

    jobs = from(j in Oban.Job, where: j.args["event_id"] == ^event.id)
    Repo.delete_all(jobs)

    root =
      Repo.get_by!(Passport.Model.GlobalPassport, user_id: ctx.owner.id)
      |> Ecto.Changeset.change(is_root: true)
      |> Repo.update!()

    assert {:ok, session} = Accounts.Profiles.BrowserSessions.create(ctx.owner)

    principal = %{
      user_id: ctx.owner.id,
      session_ref: session.browser_session_ref,
      token: session.access_token
    }

    request = %{
      owner: :asset,
      event_id: event.id,
      generation: 1,
      operation_ref: Ecto.UUID.generate(),
      reason: :configuration_restored
    }

    grants = Application.fetch_env(:groupher_server, :directed_management_grants)
    original_env = Application.get_env(:groupher_server, :env)

    Application.put_env(:groupher_server, :directed_management_grants, %{
      {:asset, :retry} => [ctx.owner.id]
    })

    Application.put_env(:groupher_server, :env, :dev)

    try do
      assert {:error, :directed_recovery_required} =
               CMS.retry_outbox_event(event.id, 1, ctx.owner, "old route")

      assert {:error, :unauthorized} =
               CMS.retry_directed_event(request, %{principal | token: "invalid"})

      assert {:error, :outbox_recovery_stale_generation} =
               CMS.retry_directed_event(%{request | generation: 2}, principal)

      System.put_env("ASSETS_HUB_DELETE_ENDPOINT", "https://other.invalid")
      assert {:error, :directed_recovery_blocked} = CMS.retry_directed_event(request, principal)
      System.put_env("ASSETS_HUB_DELETE_ENDPOINT", "https://assets.invalid")
      assert {:ok, %{outcome: :requeued}} = CMS.retry_directed_event(request, principal)
      assert {:ok, %{outcome: :already_retried}} = CMS.retry_directed_event(request, principal)
      Repo.update!(Ecto.Changeset.change(root, is_root: false))
      assert {:error, :unauthorized} = CMS.retry_directed_event(request, principal)
      assert Repo.aggregate(jobs, :count) == 1
      assert Repo.get!(Model.Event, source.id) == source
      assert Repo.get!(Event, event.id).operation_ref == event.operation_ref
    after
      Application.put_env(:groupher_server, :env, original_env)

      case grants do
        {:ok, value} -> Application.put_env(:groupher_server, :directed_management_grants, value)
        :error -> Application.delete_env(:groupher_server, :directed_management_grants)
      end
    end
  end

  defp delete_asset(ctx, command) do
    CMS.Assets.delete(ctx.community, ctx.asset.id, ctx.owner, command)
  end

  defp evidence(ctx, command) do
    operation = Repo.get_by!(CommandReceipt, command_id: command).operation_ref

    {Repo.get_by!(Event,
       event: "asset.provider_delete",
       resource_id: to_string(ctx.asset.id),
       operation_ref: operation
     ), Repo.get_by!(Model.Event, type: "community_asset_deleted", operation_ref: operation)}
  end
end
