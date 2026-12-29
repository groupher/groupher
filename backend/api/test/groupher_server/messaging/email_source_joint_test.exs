defmodule GroupherServer.Test.Messaging.EmailSourceJointTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, EventHub, Messaging, Repo, Subs}
  alias Messaging.{EmailWorker, DeliveryProvider, DeliveryStore, EmailScheduler}
  alias CMS.Comments.NoticeFact
  alias CMS.Model.{Article, ArticlePublic, ArticleWorkingCopy, CommandReceipt, PostPublication}
  alias EventHub.Model.{Event, WorkItem}
  alias EventHub.{Runner, WorkItems}
  alias Subs.Commands.UpdatePost

  setup do
    for key <- [
          :subs_community_commands,
          :post_publication_joint,
          :post_comment_joint,
          :post_resource_joint,
          :article_edit_mention_joint,
          :direct_preferences
        ] do
      old = Application.fetch_env(:groupher_server, key)
      Application.put_env(:groupher_server, key, true)

      on_exit(fn ->
        case old do
          {:ok, value} -> Application.put_env(:groupher_server, key, value)
          :error -> Application.delete_env(:groupher_server, key)
        end
      end)
    end

    {:ok, author} = db_insert(:user)
    {:ok, reader} = db_insert(:user, %{email: "joint-email@example.invalid"})
    {:ok, actor} = db_insert(:user)

    {:ok, ledger} = DeliveryProvider.start_link()
    previous = Application.fetch_env(:groupher_server, :email_delivery)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:groupher_server, :email_delivery, value)
        :error -> Application.delete_env(:groupher_server, :email_delivery)
      end
    end)

    config = %{
      provider: "isolated",
      enabled: true,
      credential: "local",
      account: Ecto.UUID.generate(),
      ledger: ledger,
      sink: self()
    }

    Application.put_env(:groupher_server, :email_delivery, config)
    conn = simu_conn(:user, reader)
    query = "query { emailPreferences { verified enabled revision } }"
    assert %{"verified" => false, "enabled" => false, "revision" => 0} = gq_query(conn, query)

    assert %{"requested" => true} =
             gq_mutation(conn, "mutation { requestEmailVerification { requested } }", %{})

    assert_receive {:email_verification, "joint-email@example.invalid", token}

    confirm =
      "mutation Verify($token: String!) { confirmEmailVerification(token: $token) { verified enabled revision } }"

    assert %{"verified" => true, "enabled" => false, "revision" => revision} =
             gq_mutation(conn, confirm, %{token: token})

    update =
      "mutation Update($revision: Int!) { updateEmailPreferences(enabled: true, revision: $revision) { verified enabled revision } }"

    assert %{"enabled" => true} = settings = gq_mutation(conn, update, %{revision: revision})
    assert ^settings = gq_query(conn, query)
    assert %{"verified" => false, "enabled" => false} = gq_query(simu_conn(:user, actor), query)

    {:ok, site} = mock_community(author)
    attrs = mock_attrs(:post, %{community_id: site.id, author: %{user: author}})

    assert {:ok, post} =
             create_published_article(site, :post, attrs, author,
               command_id: Ecto.UUID.generate()
             )

    fact = Repo.get_by!(PostPublication, target_ref: post.id)
    %{site: site, reader: reader, actor: actor, post: post, fact: fact, ledger: ledger}
  end

  test "同一评论提及和 Match 合并，断连后原键恢复，重放不重投", f do
    enable_subscription(f)
    {comment, scan} = create(f, mention(f.reader))
    event = direct(f, scan.operation_ref)
    consume(event, NoticeFact.registry!(), :post_comment_notice)
    match = consume_match(scan)
    assert reasons(comment, f.reader) == ["mention", "subscription"]

    assert {:ok, [delivery]} =
             DeliveryStore.scan_due(f.reader.id, System.system_time(:second), 10)

    assert {:ok, %{state: :unknown, identity: identity, items: [^delivery]}} =
             EmailWorker.run_once(f.reader.id, :disconnect)

    assert_receive {:email_delivery, "joint-email@example.invalid", message}
    assert message.reauthorize_path == "/inbox"
    refute String.contains?(message.body, f.reader.login)

    assert {:ok, :idle} = EmailWorker.run_once(f.reader.id, :accept)

    assert {:ok, [{_, {:ok, %{identity: ^identity, state: :confirmed}}}]} =
             EmailWorker.reconcile_page(0, 10)

    assert {:ok, %{state: :confirmed}} = DeliveryProvider.reconcile(f.ledger, identity)
    assert {:ok, []} = EmailWorker.reconcile_page(0, 10)
    {:email, account, key, _} = identity

    assert [digest] =
             Repo.all(
               from(a in "email_attempts",
                 join: receipt in "email_receipts",
                 on: receipt.attempt_id == a.id,
                 where: a.account == ^account and a.request_key == ^key,
                 select: receipt.receipt_digest
               ),
               prefix: "messaging"
             )

    assert byte_size(digest) == 32
    assert {:ok, _} = EventHub.handoff(NoticeFact.registry!(), event.id, %{})
    assert {:ok, _} = EventHub.handoff(Subs.ResourceEvents.registry!(), match.id, %{})
    assert {:ok, :idle} = EmailWorker.run_once(f.reader.id, :accept)
    refute_received {:email_delivery, _, _}
    assert {:ok, %{entries: [_]}} = Messaging.inbox_page(f.reader.id, :mention, 10, nil)
  end

  @tag :tmp_dir
  test "调度恢复原供应商受理，缺凭据时拒绝领取，关闭时停止", f do
    config = Application.fetch_env!(:groupher_server, :email_delivery)
    scheduler = %{enabled: true, interval_ms: 1000, batch_size: 10}
    assert {:error, :scheduler_disabled} = EmailScheduler.start_link([])
    Application.put_env(:groupher_server, :email_delivery, Map.put(config, :scheduler, scheduler))
    assert {:error, :scheduler_disabled} = EmailScheduler.start_link([])
    path = Path.join(f.tmp_dir, "isolated-mail.dets")
    {:ok, ledger} = DeliveryProvider.start_link(:new, path)
    config = Map.merge(config, %{scheduler: scheduler, ledger: ledger})
    Application.put_env(:groupher_server, :email_delivery, Map.delete(config, :credential))
    assert {:error, :scheduler_disabled} = EmailScheduler.start_link([])
    {_, scan} = create(f, mention(f.reader))
    consume(direct(f, scan.operation_ref), NoticeFact.registry!(), :post_comment_notice)
    assert {:error, :provider_unavailable} = EmailWorker.dispatch_page(0, 10)
    refute_received {:email_delivery, _, _}
    Application.put_env(:groupher_server, :email_delivery, config)

    assert {:ok, %{state: :unknown, identity: identity}} =
             EmailWorker.run_once(f.reader.id, :disconnect)

    assert_receive {:email_delivery, "joint-email@example.invalid", _}
    assert {:ok, :closed} = DeliveryProvider.close(ledger)
    {:ok, restored} = DeliveryProvider.start_link(:restore, path)
    config = %{config | ledger: restored}
    Application.put_env(:groupher_server, :email_delivery, config)
    {_, fresh} = create(f, mention(f.reader))
    consume(direct(f, fresh.operation_ref), NoticeFact.registry!(), :post_comment_notice)
    {:ok, pid} = EmailScheduler.start_link([])
    Ecto.Adapters.SQL.Sandbox.allow(Repo, self(), pid)
    assert_receive {:email_delivery, "joint-email@example.invalid", _}, 5000
    assert %{dispatch: cursor} = :sys.get_state(pid)
    assert cursor > 0
    assert {:ok, %{state: :confirmed}} = DeliveryStore.proof(identity)
    assert {:ok, []} = EmailWorker.reconcile_page(0, 10)
    refute_received {:email_delivery, _, _}
    ref = Process.monitor(pid)
    Application.put_env(:groupher_server, :email_delivery, %{config | enabled: false})
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 5000
    assert {:ok, :closed} = DeliveryProvider.close(restored)
  end

  test "独立 Match 原授权允许邮件，关闭后再开启拒绝旧发生", f do
    rule = enable_subscription(f)
    {_, scan} = create(f, mock_comment("subscription only"))
    consume_match(scan)
    assert {:ok, %{state: :confirmed}} = EmailWorker.run_once(f.reader.id, :accept)
    {_, second} = create(f, mock_comment("old match"))
    consume_match(second)
    disabled = change(f, rule, :disable_email)
    change(f, disabled, :enable_email)
    assert {:ok, :skipped} = EmailWorker.run_once(f.reader.id, :accept)
    assert {:ok, :idle} = EmailWorker.run_once(f.reader.id, :accept)
  end

  test "关闭站内后原提及仅邮件，无展示行", f do
    assert {:ok, _} =
             Messaging.update_direct_preferences(f.reader, Ecto.UUID.generate(), %{
               enabled: false,
               generation: 0
             })

    {_, scan} = create(f, mention(f.reader))
    consume(direct(f, scan.operation_ref), NoticeFact.registry!(), :post_comment_notice)
    assert {:ok, %{entries: []}} = Messaging.inbox_page(f.reader.id, :mention, 10, nil)
    assert {:ok, [id]} = DeliveryStore.scan_due(f.reader.id, System.system_time(:second), 1)

    assert {:ok, [{^id, {:ok, %{state: :confirmed, identity: identity}}}]} =
             EmailWorker.dispatch_page(id - 1, 1)

    assert_receive {:email_delivery, "joint-email@example.invalid", _}
    assert {:ok, %{state: :confirmed}} = DeliveryProvider.reconcile(f.ledger, identity)
    refute_received {:email_delivery, _, _}
    assert {:ok, :idle} = EmailWorker.run_once(f.reader.id, :accept)
  end

  test "地址代次中断取消旧排期，继续处理新发生", f do
    {_, first} = create(f, mention(f.reader))
    consume(direct(f, first.operation_ref), NoticeFact.registry!(), :post_comment_notice)
    assert {:ok, %{revision: revision}} = Messaging.email_preferences(f.reader.id)

    assert {:ok, %{revision: later}} =
             Messaging.update_email_preferences(f.reader.id, false, revision)

    assert {:ok, _} = Messaging.update_email_preferences(f.reader.id, true, later)
    {_, second} = create(f, mention(f.reader))
    consume(direct(f, second.operation_ref), NoticeFact.registry!(), :post_comment_notice)
    assert {:ok, :skipped} = EmailWorker.run_once(f.reader.id, :accept)
    assert {:ok, %{state: :confirmed}} = EmailWorker.run_once(f.reader.id, :accept)
    assert {:ok, :idle} = EmailWorker.run_once(f.reader.id, :accept)
  end

  defp enable_subscription(f), do: change(f, choose(f, f.reader), :enable_email)

  test "文章编辑提及按原编辑实例只受理一次", f do
    {community, view, _, editor} = mock_article(:post)
    article = Repo.get!(Article, view.id)
    draft = Repo.get_by!(ArticleWorkingCopy, article_id: article.id, scope_type: :default)
    public = Repo.get!(ArticlePublic, article.id)

    assert {:ok, saved} =
             CMS.Articles.save_working_copy(
               article,
               community,
               draft.id,
               %{body_bag: mention(f.reader)},
               draft.revision,
               editor,
               Ecto.UUID.generate()
             )

    command = Ecto.UUID.generate()

    assert {:ok, _} =
             CMS.Articles.publish_article(
               article,
               community,
               %{working_copy_id: draft.id, revision: saved.revision},
               public.snapshot_id,
               editor,
               command
             )

    operation = Repo.get_by!(CommandReceipt, command_id: command).operation_ref
    event = Repo.get_by!(Event, type: "article_edit_mention_recorded", operation_ref: operation)
    consume(event, CMS.Articles.EditMention.registry!(), :article_edit_mention)
    assert {:ok, %{state: :confirmed}} = EmailWorker.run_once(f.reader.id, :accept)
    assert {:ok, :idle} = EmailWorker.run_once(f.reader.id, :accept)
  end

  defp change(f, current, action) do
    assert {:ok, %{current: updated}} =
             UpdatePost.execute(f.post, f.reader, Ecto.UUID.generate(), %{
               action: action,
               scope_ref: f.fact.scope_ref,
               option: :post_comment,
               subscription_id: current.subscription_id,
               revision: current.revision
             })

    updated
  end

  defp consume_match(scan) do
    registry = Subs.ResourceEvents.registry!()
    consume(scan, registry, :isolated_subs_resource)
    event = Repo.get_by!(Event, type: "subs_post_resource_matched", causation_id: scan.id)
    consume(event, registry, :isolated_subs_resource)
    event
  end

  defp mention(user) do
    node = %{
      "type" => "mention",
      "key" => "user:#{user.login}",
      "children" => [%{"text" => user.login}]
    }

    mock_body_bag(Jason.encode!([%{"type" => "p", "children" => [node]}]))
  end

  defp direct(f, operation) do
    Repo.get_by!(Event,
      type: "post_comment_noticed",
      operation_ref: operation,
      suboperation_ref: "#{f.fact.scope_ref}:#{f.reader.id}"
    )
  end

  defp choose(f, user) do
    assert {:ok, %{current: current}} =
             UpdatePost.execute(f.post, user, Ecto.UUID.generate(), %{
               action: :select,
               scope_ref: f.fact.scope_ref,
               option: :post_comment,
               subscription_id: 0,
               revision: 0
             })

    current
  end

  defp create(f, body) do
    command = Ecto.UUID.generate()

    create = fn ->
      CMS.Comments.create_comment(
        f.site,
        :post,
        article_inner_id(f.post, f.site),
        body,
        f.actor,
        command
      )
    end

    assert {:ok, comment} = create.()
    assert {:ok, %{id: id}} = create.()
    assert id == comment.id
    receipt = Repo.get_by!(CommandReceipt, command_id: command)

    opened =
      Repo.get_by!(Event, type: "post_comment_opened", operation_ref: receipt.operation_ref)

    source = Repo.get_by!(Event, type: "subs_post_resource_scan", causation_id: opened.id)
    {comment, source}
  end

  defp consume(event, registry, listener) do
    assert {:ok, _} = EventHub.handoff(registry, event.id, %{})
    work = Repo.get_by!(WorkItem, event_id: event.id, listener_key: Atom.to_string(listener))
    assert {:ok, claim} = WorkItems.claim(work.id)
    assert {:ok, [%{status: :completed}]} = Runner.run(registry, listener, [claim])
  end

  defp reasons(comment, user) do
    Repo.all(
      from(n in "notice_facts",
        join: r in "notice_reasons",
        on: r.notice_id == n.id,
        where: n.recipient_id == ^user.id and n.occurrence_ref == ^Integer.to_string(comment.id),
        where: not is_nil(r.confirmed_at) and is_nil(r.revoked_at),
        order_by: r.type,
        select: r.type
      ),
      prefix: "messaging"
    )
  end
end
