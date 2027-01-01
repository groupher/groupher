defmodule GroupherServer.Test.CMS.DocTree.SharedCacheInvalidationTest do
  use GroupherServer.TestMate, async: false

  alias CMS.DocTree.Commands.{BeginEdit, CreateWorkspaceNode, Enqueue, ReleaseQueue}
  alias CMS.DocTree.Publish.Queue
  alias CMS.Docs.{Collections, Impact}
  alias CMS.Docs.Commands.MirrorPage

  alias CMS.Model.{
    ArticlePublic,
    ArticleWorkingCopy,
    CommandReceipt,
    CommunityLifecycle,
    DocsCollection,
    DocsRelease,
    DocsTreeNode
  }

  alias CMS.Outbox.Event
  alias GroupherServer.{Jobs, Performance, PublicCache}
  alias Performance.SqlCapture

  defmodule PressEndpoint do
    @moduledoc false
    import Plug.Conn

    def init(owner), do: owner

    def call(conn, owner) do
      {:ok, body, conn} = read_body(conn)
      send(owner, {:press, conn.request_path, Jason.decode!(body)})
      conn |> put_resp_content_type("application/json") |> send_resp(200, ~s({"ok":true}))
    end
  end

  setup do
    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})
    cloudflare = Application.fetch_env(:groupher_server, PublicCache.Cloudflare)
    environment = Application.fetch_env(:groupher_server, :env)
    endpoint = System.get_env("PRESS_INTERNAL_URL")
    resource = System.get_env("PRESS_INTERNAL_RESOURCE")
    Application.put_env(:groupher_server, :env, :dev)

    on_exit(fn ->
      restore_app(PublicCache.Cloudflare, cloudflare)
      restore_app(:env, environment)
      restore_env("PRESS_INTERNAL_URL", endpoint)
      restore_env("PRESS_INTERNAL_RESOURCE", resource)
    end)

    {community, article, _, actor} = mock_article(:doc)
    %{community: community, article: article, actor: actor}
  end

  test "发布冻结跨集合镜像受众，重放只投递各社区一次", f do
    {:ok, peer} = mock_community(f.actor)
    {:ok, peer} = Collections.ensure_default(peer)
    mirror(f, peer, true)
    {:ok, second} = Collections.create(peer, %{slug: "second", title: "Second"})
    mirror(f, second, true)
    {:ok, same_site} = Collections.create(f.community, %{slug: "same-site", title: "Same site"})
    mirror(f, same_site, true)

    for state <- [:draft, :binding, :archived] do
      {:ok, excluded} = mock_community(f.actor)
      {:ok, excluded} = Collections.ensure_default(excluded)
      mirror(f, excluded, state == :archived)

      case state do
        :binding ->
          Repo.delete_all(from(n in DocsTreeNode, where: n.community_id == ^excluded.id))

        :archived ->
          Repo.get!(DocsCollection, excluded.docs_collection_id)
          |> Ecto.Changeset.change(archived_at: DateTime.utc_now(:second))
          |> Repo.update!()

        :draft ->
          :ok
      end
    end

    old_release_ids =
      Repo.all(from(r in DocsRelease, where: r.community_id == ^peer.id, select: r.id))

    {{:ok, result}, capture} =
      SqlCapture.capture(f.article.id, "共享 Docs 缓存受众", fn -> {:ok, publish_title(f)} end)

    assert capture.status == "collected"
    assert Enum.any?(capture.queries, &(&1.source == "doc_tree_nodes" and &1.verb == "SELECT"))
    assert SqlCapture.counts(capture.queries)["sql-count"] > 0

    operation = Repo.get_by!(CommandReceipt, command_id: result.command_id).operation_ref

    parent =
      Repo.get_by!(Event,
        operation_ref: operation,
        resource_id: f.article.id,
        event: "article.updated"
      )

    frozen = cache_events(operation)

    assert Enum.frequencies_by(frozen, & &1.event) == %{
             "article.cdn_purge" => 1,
             "press.cache_invalidation" => 1
           }

    assert Enum.all?(
             frozen,
             &(&1.dedupe_key == CMS.Outbox.DedupeKey.encode([parent.id, peer.id]))
           )

    assert {:ok, replay} =
             ReleaseQueue.execute(
               f.community,
               result.revision,
               f.actor,
               result.command_id,
               result.impact_token
             )

    assert replay.release_id == result.release_id
    assert cache_events(operation) == frozen

    binding = Repo.get_by!(ArticleBinding, article_id: f.article.id, community_id: peer.id)
    path = %{community: peer.slug, thread: :doc, inner_id: binding.inner_id}
    assert {:ok, detail} = FrontDesk.article(path)
    assert detail.snapshot_id == result.snapshot_id
    assert detail.title == "Shared cache update"

    assert Repo.all(from(r in DocsRelease, where: r.community_id == ^peer.id, select: r.id)) ==
             old_release_ids

    # 原目录随后变化，已登记任务仍使用发布时冻结的路由和社区。
    Repo.delete_all(from(n in DocsTreeNode, where: n.community_id == ^peer.id))
    assert {:ok, :pass} = deliver(Jobs.CMSOutboxArticle, parent)
    assert {:ok, :pass} = deliver(Jobs.CMSOutboxArticle, parent)
    events = cache_events(operation)

    assert Enum.frequencies_by(events, & &1.event) == %{
             "article.cdn_purge" => 2,
             "press.cache_invalidation" => 2
           }

    assert Enum.filter(events, &(&1.id in Enum.map(frozen, fn e -> e.id end))) == frozen

    start_press()
    owner = self()

    Application.put_env(:groupher_server, PublicCache.Cloudflare,
      zone_id: "fixture",
      api_token: "fixture",
      req_options: [
        plug: fn conn ->
          {:ok, body, conn} = Plug.Conn.read_body(conn)
          send(owner, {:purge, Jason.decode!(body)})

          conn
          |> Plug.Conn.put_resp_content_type("application/json")
          |> Plug.Conn.send_resp(200, ~s({"success":true}))
        end
      ]
    )

    for site <- [f.community, peer] do
      site_binding = Repo.get_by!(ArticleBinding, article_id: f.article.id, community_id: site.id)

      press =
        Enum.find(
          events,
          &(&1.event == "press.cache_invalidation" and &1.resource_id == to_string(site.id))
        )

      cdn =
        Enum.find(
          events,
          &(&1.event == "article.cdn_purge" and &1.data["community_id"] == site.id)
        )

      assert cdn.resource_id == f.article.id
      assert cdn.data["snapshot_id"] == result.snapshot_id
      assert cdn.data["release_id"] == result.release_id
      assert cdn.data["source_event"] == "article.updated"

      tags = [
        PublicCache.Tags.article_detail(site.slug, :doc, site_binding.inner_id),
        PublicCache.Tags.article_list(site.slug, :doc)
      ]

      assert {:ok, ^tags} = PublicCache.scope_tags(:article_content_changed, cdn.data)
      assert {:ok, :pass} = deliver(Jobs.CMSOutboxPress, press)
      slug = site.slug
      assert_receive {:press, "/internal/invalidate", %{"community" => ^slug}}
      assert {:ok, :pass} = deliver(Jobs.CMSOutboxCDN, cdn)
      assert_receive {:purge, %{"tags" => ^tags}}
      assert {:ok, :pass} = deliver(Jobs.CMSOutboxPress, press)
      assert {:ok, :pass} = deliver(Jobs.CMSOutboxCDN, cdn)
      refute_received {:press, _, _}
      refute_received {:purge, _}

      for intent <- [press, cdn] do
        assert Repo.get!(Event, intent.id).status == :done

        assert Repo.aggregate(
                 from(j in Oban.Job, where: j.args["event_id"] == ^intent.id),
                 :count
               ) == 1
      end
    end
  end

  test "只读社区仍需清缓存，暂停与归档社区不登记任务", f do
    [read_only | _] =
      for state <- [:read_only, :suspended, :archived] do
        {:ok, peer} = mock_community(f.actor)
        {:ok, peer} = Collections.ensure_default(peer)
        mirror(f, peer, true)

        Repo.get_by!(CommunityLifecycle, community_id: peer.id)
        |> Ecto.Changeset.change(state: state)
        |> Repo.update!()

        peer.id
      end

    result = publish_title(f)
    operation = Repo.get_by!(CommandReceipt, command_id: result.command_id).operation_ref
    events = cache_events(operation)
    assert length(events) == 2

    assert Enum.any?(
             events,
             &(&1.event == "press.cache_invalidation" and &1.resource_id == to_string(read_only))
           )

    assert Enum.any?(
             events,
             &(&1.event == "article.cdn_purge" and &1.data["community_id"] == read_only)
           )
  end

  test "发布事务回滚时共享缓存事件和唤醒一起回滚", f do
    {:ok, peer} = mock_community(f.actor)
    {:ok, peer} = Collections.ensure_default(peer)
    mirror(f, peer, true)
    before_events = Repo.all(from(e in Event, select: e.id)) |> Enum.sort()
    before_jobs = Repo.all(from(j in Oban.Job, select: j.id)) |> Enum.sort()
    public = Repo.get!(ArticlePublic, f.article.id)

    assert {:error, :fixture_rollback} =
             Repo.transact_result(fn ->
               result = publish_title(f)

               operation =
                 Repo.get_by!(CommandReceipt, command_id: result.command_id).operation_ref

               assert length(cache_events(operation)) == 2
               {:error, :fixture_rollback}
             end)

    assert Repo.get!(ArticlePublic, f.article.id) == public
    assert Repo.all(from(e in Event, select: e.id)) |> Enum.sort() == before_events
    assert Repo.all(from(j in Oban.Job, select: j.id)) |> Enum.sort() == before_jobs
  end

  test "镜像 CDN 恢复沿发布社区的后续 Release 查找同一目标", f do
    {:ok, peer} = mock_community(f.actor)
    {:ok, peer} = Collections.ensure_default(peer)
    mirror(f, peer, true)

    publish = fn title ->
      result = publish_title(f, title)
      operation = Repo.get_by!(CommandReceipt, command_id: result.command_id).operation_ref
      Enum.find(cache_events(operation), &(&1.event == "article.cdn_purge"))
    end

    old = publish.("First published version")
    failed = old |> Ecto.Changeset.change(status: :failed) |> Repo.update!()
    assert {:ok, %{outcome: :pending}} = CMS.Articles.Effects.recovery_status(failed)

    replacement = publish.("Next published version")
    assert replacement.data["community_id"] == peer.id

    assert {:ok, %{outcome: :superseded, superseded_by: id}} =
             CMS.Articles.Effects.recovery_status(failed)

    assert id == replacement.id
    assert replacement.data["release_community_id"] == f.community.id

    Repo.delete!(replacement)
    assert {:ok, %{outcome: :pending}} = CMS.Articles.Effects.recovery_status(failed)
  end

  test "CDN 失败不阻止 Press，重试复用同一事件", f do
    {:ok, peer} = mock_community(f.actor)
    {:ok, peer} = Collections.ensure_default(peer)
    mirror(f, peer, true)
    result = publish_title(f)
    operation = Repo.get_by!(CommandReceipt, command_id: result.command_id).operation_ref
    events = cache_events(operation)
    press = Enum.find(events, &(&1.event == "press.cache_invalidation"))
    cdn = Enum.find(events, &(&1.event == "article.cdn_purge"))
    start_press()
    {:ok, state} = start_supervised({Agent, fn -> 503 end})

    Application.put_env(:groupher_server, PublicCache.Cloudflare,
      zone_id: "fixture",
      api_token: "fixture",
      req_options: [
        plug: fn conn ->
          status = Agent.get(state, & &1)

          conn
          |> Plug.Conn.put_resp_content_type("application/json")
          |> Plug.Conn.send_resp(status, Jason.encode!(%{success: status == 200}))
        end
      ]
    )

    assert {:error, _} = deliver(Jobs.CMSOutboxCDN, cdn)
    refute Repo.get!(Event, cdn.id).status == :done
    assert {:ok, :pass} = deliver(Jobs.CMSOutboxPress, press)
    slug = peer.slug
    assert_receive {:press, "/internal/invalidate", %{"community" => ^slug}}
    Agent.update(state, fn _ -> 200 end)

    Repo.get!(Event, cdn.id)
    |> Ecto.Changeset.change(available_at: DateTime.utc_now(:second))
    |> Repo.update!()

    assert {:ok, :pass} = deliver(Jobs.CMSOutboxCDN, cdn)
    assert Repo.get!(Event, cdn.id).status == :done
    assert Repo.get!(ArticlePublic, f.article.id).snapshot_id == result.snapshot_id
    assert length(cache_events(operation)) == 2
  end

  defp mirror(f, target, publish?) do
    tab = create_node(target, f.actor, %{type: :tab, title: "Docs"})

    group =
      create_node(target, f.actor, %{type: :group, title: "Guide", parent_node_id: tab.node_id})

    {:ok, queue} = Queue.read(target)

    attrs = %{
      article_id: f.article.id,
      source_community: f.community.slug,
      source_collection_id: f.community.docs_collection_id,
      parent_node_id: group.node_id
    }

    assert {:ok, _} =
             MirrorPage.execute(
               target,
               queue.tree_lock_version,
               attrs,
               f.actor,
               Ecto.UUID.generate()
             )

    if publish?, do: release(target, f.actor)
  end

  defp create_node(community, actor, attrs) do
    {:ok, queue} = Queue.read(community)

    {:ok, node} =
      CreateWorkspaceNode.execute(
        community,
        queue.tree_lock_version,
        attrs,
        actor,
        Ecto.UUID.generate()
      )

    node
  end

  defp publish_title(f, title \\ "Shared cache update") do
    public = Repo.get!(ArticlePublic, f.article.id)

    assert {:ok, opened} =
             BeginEdit.execute(
               f.community,
               f.article.id,
               public.snapshot_id,
               f.actor,
               Ecto.UUID.generate()
             )

    work = Repo.get!(ArticleWorkingCopy, opened.working_copy_id)

    assert {:ok, saved} =
             CMS.Articles.Commands.SaveWorkingCopy.execute(
               f.article,
               f.community,
               work.id,
               %{title: title},
               work.revision,
               f.actor,
               Ecto.UUID.generate()
             )

    {:ok, queue} = Queue.read(f.community)

    assert {:ok, _} =
             Enqueue.execute(
               f.community,
               queue.queue_revision,
               [%{article_id: f.article.id, default_revision: saved.revision}],
               f.actor,
               Ecto.UUID.generate()
             )

    release(f.community, f.actor)
  end

  defp release(community, actor) do
    {:ok, queue} = Queue.read(community)
    {:ok, %{token: token}} = Impact.preview(community, actor)
    command_id = Ecto.UUID.generate()

    assert {:ok, result} =
             ReleaseQueue.execute(community, queue.queue_revision, actor, command_id, token)

    %{
      release_id: result.release_id,
      snapshot_id: result_snapshot(result.release_id),
      revision: queue.queue_revision,
      command_id: command_id,
      impact_token: token
    }
  end

  defp result_snapshot(release_id) do
    Repo.one(
      from(r in CMS.Model.DocsReleaseArticle,
        where: r.release_id == ^release_id,
        select: r.snapshot_id
      )
    )
  end

  defp cache_events(operation) do
    Repo.all(
      from(e in Event,
        where:
          e.operation_ref == ^operation and
            e.event in ["press.cache_invalidation", "article.cdn_purge"],
        order_by: e.id
      )
    )
  end

  defp deliver(worker, event) do
    worker.perform(%Oban.Job{args: %{"event_id" => event.id}, attempt: 1, max_attempts: 8})
  end

  defp start_press do
    ref = Module.concat(__MODULE__, "Endpoint#{System.unique_integer([:positive])}")
    {:ok, _} = Plug.Cowboy.http(PressEndpoint, self(), port: 0, ref: ref)
    on_exit(fn -> Plug.Cowboy.shutdown(ref) end)
    endpoint = "http://127.0.0.1:#{:ranch.get_port(ref)}"
    resource = "#{endpoint}/internal"
    System.put_env("PRESS_INTERNAL_URL", endpoint)
    System.put_env("PRESS_INTERNAL_RESOURCE", resource)

    :ets.insert(
      :groupher_service_token_cache,
      {{resource, ["press:cache:invalidate"]}, "fixture", System.system_time(:second) + 3_600}
    )

    on_exit(fn ->
      :ets.delete(:groupher_service_token_cache, {resource, ["press:cache:invalidate"]})
    end)
  end

  defp restore_app(key, {:ok, value}), do: Application.put_env(:groupher_server, key, value)
  defp restore_app(key, :error), do: Application.delete_env(:groupher_server, key)
  defp restore_env(key, nil), do: System.delete_env(key)
  defp restore_env(key, value), do: System.put_env(key, value)
end
