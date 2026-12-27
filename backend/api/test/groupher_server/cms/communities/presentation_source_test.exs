defmodule GroupherServer.Test.CMS.Communities.PresentationSourceTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, EventHub, Jobs, Performance, PublicCache, Repo}
  alias CMS.Model.{CommandReceipt, Community}
  alias EventHub.Model
  alias Performance.SqlCapture
  alias PublicCache.{Cloudflare, Model.Invalidation}

  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"

  setup do
    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})
    {community, _, _, owner} = mock_article(:post)
    scopes = Application.get_env(:groupher_server, :event_hub_live_scopes, [])
    config = Application.fetch_env(:groupher_server, Cloudflare)

    on_exit(fn ->
      Application.put_env(:groupher_server, :event_hub_live_scopes, scopes)
      EventHub.install_registry!()

      case config do
        {:ok, value} -> Application.put_env(:groupher_server, Cloudflare, value)
        :error -> Application.delete_env(:groupher_server, Cloudflare)
      end
    end)

    Application.put_env(:groupher_server, Cloudflare,
      zone_id: "fixture-zone",
      api_token: "unused"
    )

    Application.put_env(:groupher_server, :event_hub_live_scopes, [:community_presentation])
    EventHub.install_registry!()
    %{community: community, owner: owner}
  end

  test "社区原更新和重放只登记一份 CDN 任务", ctx do
    command = Ecto.UUID.generate()

    run = fn ->
      CMS.Communities.update(ctx.community, %{title: "Updated presentation"}, ctx.owner, command)
    end

    {result, sql} = SqlCapture.capture("community", "presentation", run)
    assert {:ok, _} = result
    assert {:ok, _} = run.()
    assert Repo.get!(Community, ctx.community.id).title == "Updated presentation"
    operation = Repo.get_by!(CommandReceipt, command_id: command).operation_ref
    row = Repo.get_by!(Invalidation, causation_id: operation)

    source =
      Repo.get_by!(Model.Event,
        type: "community_presentation_registered",
        operation_ref: operation
      )

    assert row.type == :community_presentation_changed
    assert row.community_id == ctx.community.id
    assert row.payload["tags"] == [PublicCache.Tags.community(ctx.community.slug)]
    assert row.payload["zone"] == "fixture-zone"
    assert source.payload["invalidation_ref"] == row.id
    assert source.occurred_at == row.inserted_at
    assert Jobs.public_cache_purge_registered?(row.id)

    refute Repo.get_by(CMS.Outbox.Event,
             event: "community.presentation_changed",
             operation_ref: operation
           )

    assert {:ok, ^row} =
             Repo.transact_result(fn ->
               CMS.Dashboard.Effects.enqueue_presentation_changed(ctx.community, operation)
             end)

    assert Repo.get_by!(Model.Event, operation_ref: operation, type: source.type) == source

    IO.inspect({SqlCapture.counts(sql.queries)["sql-count"], sql.elapsedUs},
      label: "community presentation SQL"
    )
  end

  test "缺少 zone 回滚真实变更，不退回原 Outbox", ctx do
    Application.put_env(:groupher_server, Cloudflare, [])
    command = Ecto.UUID.generate()

    assert {:error, _} =
             CMS.Communities.update(
               ctx.community,
               %{title: "Should roll back"},
               ctx.owner,
               command
             )

    assert Repo.get!(Community, ctx.community.id).title == ctx.community.title
    refute Repo.get_by(CommandReceipt, command_id: command)
  end

  test "关闭装配后继续登记原 CMS Outbox", ctx do
    Application.put_env(:groupher_server, :event_hub_live_scopes, [])
    EventHub.install_registry!()
    command = Ecto.UUID.generate()

    assert {:ok, _} =
             CMS.Communities.update(
               ctx.community,
               %{title: "Legacy presentation"},
               ctx.owner,
               command
             )

    operation = Repo.get_by!(CommandReceipt, command_id: command).operation_ref

    assert Repo.get_by!(CMS.Outbox.Event,
             event: "community.presentation_changed",
             operation_ref: operation
           )

    refute Repo.get_by(Invalidation, causation_id: operation)
  end
end
