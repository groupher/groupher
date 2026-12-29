defmodule GroupherServer.Test.CMS.Articles.DefaultArticleMentionTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.{EventHub, Jobs, Messaging}
  alias CMS.Model.{Article, ArticlePublic, ArticleWorkingCopy}
  alias CMS.Outbox.Event

  setup do
    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})
    :ok
  end

  test "私有编辑提及只对原成员实例可读，重新加入不恢复旧消息" do
    {:ok, owner} = db_insert(:user)
    {:ok, recipient} = db_insert(:user)
    {:ok, site} = mock_community(owner)
    initial = %{action: :private, user_id: 0, member_id: 0, boundary: 0}
    assert {:ok, _} = CMS.update_private_membership(site, owner, Ecto.UUID.generate(), initial)
    grant = %{initial | action: :grant, user_id: recipient.id, boundary: 1}

    assert {:ok, %{receipt: %{"member_id" => member}}} =
             CMS.update_private_membership(site, owner, Ecto.UUID.generate(), grant)

    attrs = mock_attrs(:post, %{community_id: site.id, author: %{user: owner}})

    assert {:ok, %{article: view}} =
             change(
               :publication,
               site,
               nil,
               attrs,
               owner,
               mock_comment("plain"),
               Ecto.UUID.generate()
             )

    body =
      mock_body_bag(
        Jason.encode!([
          %{
            type: "p",
            id: "m1",
            children: [
              %{
                type: "mention",
                key: "user:#{recipient.login}",
                children: [%{text: recipient.login}]
              }
            ]
          }
        ])
      )

    command = Ecto.UUID.generate()
    assert {:ok, _} = change(:edit, site, view, attrs, owner, body, command)
    job = notice_job(command)
    assert {:ok, :pass} = deliver(job)
    assert {:ok, %{entries: [%{id: id}]}} = Messaging.inbox_page(recipient.id, :mention, 10, nil)
    assert {:ok, _} = Messaging.inbox_detail(recipient.id, to_string(id))

    revoke = %{grant | action: :revoke, member_id: member, boundary: 2}
    assert {:ok, _} = CMS.update_private_membership(site, owner, Ecto.UUID.generate(), revoke)
    assert {:error, _} = Messaging.inbox_detail(recipient.id, to_string(id))

    assert {:ok, _} =
             CMS.update_private_membership(site, owner, Ecto.UUID.generate(), %{
               grant
               | boundary: 3
             })

    assert {:error, _} = Messaging.inbox_detail(recipient.id, to_string(id))
    assert {:ok, %{entries: []}} = Messaging.inbox_page(recipient.id, :mention, 10, nil)
    assert {:ok, :pass} = deliver(job)
    assert {:ok, %{entries: []}} = Messaging.inbox_page(recipient.id, :mention, 10, nil)
  end

  test "只启用直接提及时 Post 首发一次交接，旧传输没有待办" do
    key = :event_hub_live_scopes
    previous = Application.fetch_env!(:groupher_server, key)

    on_exit(fn ->
      Application.put_env(:groupher_server, key, previous)
      EventHub.install_registry!()
    end)

    Application.put_env(:groupher_server, key, [:direct_mentions])
    registry = EventHub.install_registry!()
    {community, view, attrs, editor} = mock_article(:post)
    {:ok, recipient} = db_insert(:user)
    set_channel(recipient, true, 0)
    command = Ecto.UUID.generate()

    mention = %{
      type: "mention",
      key: "user:#{recipient.login}",
      children: [%{text: recipient.login}]
    }

    body = mock_body_bag(Jason.encode!([%{type: "p", id: "m1", children: [mention]}]))
    assert {:ok, _} = change(:publication, community, view, attrs, editor, body, command)

    operation = Repo.get_by!(CMS.Model.CommandReceipt, command_id: command).operation_ref

    root =
      Repo.get_by!(EventHub.Model.Event, operation_ref: operation, type: "post_first_visible")

    event =
      Repo.get_by!(EventHub.Model.Event,
        causation_id: root.id,
        type: "article_first_mention_delivery"
      )

    refute Repo.get_by(Event, operation_ref: operation, event: "article.inbox_delivery")
    assert {:ok, evidence} = EventHub.handoff(registry, event.id, %{})
    assert {:ok, ^evidence} = EventHub.handoff(registry, event.id, %{})

    assert {:ok, [%{status: :completed}]} =
             EventHub.consume(registry, :article_first_mention, 0, 1)

    assert {:ok, []} = EventHub.consume(registry, :article_first_mention, 0, 1)
    assert {:ok, %{entries: [_]}} = Messaging.inbox_page(recipient.id, :mention, 10, nil)
  end

  for entry <- [:publication, :edit] do
    test "仅邮件 #{entry} 复核原授权和撤销" do
      {community, view, attrs, editor} = mock_article(:post)
      {:ok, recipient} = db_insert(:user, %{email: "direct@example.invalid"})
      set_channel(recipient, false, 0)

      assert {:ok, _} =
               Messaging.DeliveryRoute.register(
                 recipient.id,
                 0,
                 recipient.email,
                 true,
                 Ecto.UUID.generate()
               )

      body =
        mock_body_bag(
          Jason.encode!([
            %{
              type: "p",
              id: "m1",
              children: [
                %{
                  type: "mention",
                  key: "user:#{recipient.login}",
                  children: [%{text: recipient.login}]
                }
              ]
            }
          ])
        )

      command = Ecto.UUID.generate()
      assert {:ok, _} = change(unquote(entry), community, view, attrs, editor, body, command)
      job = notice_job(command)
      assert {:ok, :pass} = deliver(job)
      assert {:ok, %{entries: []}} = Messaging.inbox_page(recipient.id, :mention, 10, nil)

      {notice, reason} =
        Repo.one(
          from(n in "notice_facts",
            join: r in "notice_reasons",
            on: r.notice_id == n.id,
            join: d in "notice_deliveries",
            on: d.notice_id == n.id,
            where:
              n.recipient_id == ^recipient.id and d.channel == "email" and d.state == "pending",
            select: {n.id, r.instance_ref}
          ),
          prefix: "messaging"
        )

      verify = fn ->
        Repo.transact_result(fn ->
          Messaging.DirectEmailAccess.verify_in_transaction(
            recipient.id,
            notice,
            "mention",
            reason
          )
        end)
      end

      assert {:ok, :eligible} = verify.()
      assert {:ok, _} = Messaging.DeliveryRoute.set_enabled(recipient.id, false, 1)
      assert {:error, :unavailable} = verify.()
    end

    test "默认文章提及 #{entry} 到达本人统一 Inbox" do
      {community, view, attrs, editor} = mock_article(:post)
      {:ok, recipient} = db_insert(:user)

      assert {:error, :event_hub_disabled} = EventHub.live_registry(:direct_mentions)
      refute Application.get_env(:groupher_server, :post_publication_joint, false)
      refute Application.get_env(:groupher_server, :article_edit_mention_joint, false)

      body =
        mock_body_bag(
          Jason.encode!([
            %{
              type: "p",
              id: "m1",
              children: [
                %{
                  type: "mention",
                  key: "user:#{recipient.login}",
                  children: [%{text: recipient.login}]
                }
              ]
            }
          ])
        )

      command = Ecto.UUID.generate()

      assert {:ok, _} =
               with_wakeup(fn ->
                 change(unquote(entry), community, view, attrs, editor, body, command)
               end)

      job = notice_job(command)
      worker = inspect(Jobs.CMSMentionNotifier)

      assert [%Oban.Job{worker: ^worker, state: "available"} = scheduled] =
               Repo.all(from(j in Oban.Job, where: j.args["event_id"] == ^job.id))

      assert {:ok, :pass} = Jobs.CMSMentionNotifier.perform(scheduled)

      assert {:ok, %{entries: [_]}} = Messaging.inbox_page(recipient.id, :mention, 10, nil)
      assert {:ok, :pass} = deliver(job)

      assert {:ok, %{entries: [%{read_ref: ref}]}} =
               Messaging.inbox_page(recipient.id, :mention, 10, nil)

      assert {:ok, %{entries: []}} = Messaging.inbox_page(editor.id, :mention, 10, nil)
      assert {:error, _} = Messaging.confirm_inbox(editor.id, ref)
      assert {:ok, %{affected_count: 1}} = Messaging.confirm_inbox(recipient.id, ref)
      article = source_article(job)
      command = Ecto.UUID.generate()

      assert {:ok, _} =
               change(
                 :edit,
                 community,
                 article,
                 attrs,
                 editor,
                 mock_comment("plain text"),
                 command
               )

      assert {:ok, :pass} = command |> notice_job() |> deliver()
      assert {:ok, %{entries: []}} = Messaging.inbox_page(recipient.id, :mention, 10, nil)
      assert {:ok, :pass} = deliver(job)
      assert {:ok, %{entries: []}} = Messaging.inbox_page(recipient.id, :mention, 10, nil)
    end
  end

  for entry <- [:publication, :edit] do
    test "默认 #{entry} 回滚不留原工作，渠道关闭再开拒绝迟到发送" do
      {community, view, attrs, editor} = mock_article(:post)
      {:ok, recipient} = db_insert(:user)
      set_channel(recipient, true, 0)

      body =
        mock_body_bag(
          Jason.encode!([
            %{
              type: "p",
              id: "m2",
              children: [
                %{
                  type: "mention",
                  key: "user:#{recipient.login}",
                  children: [%{text: recipient.login}]
                }
              ]
            }
          ])
        )

      command = Ecto.UUID.generate()

      assert {:error, {source_id, job_id}} =
               Repo.transact_result(fn ->
                 assert {:ok, _} =
                          change(unquote(entry), community, view, attrs, editor, body, command)

                 job = notice_job(command)
                 assert Repo.get(EventHub.Model.Event, job.resource_id)
                 {:error, {job.resource_id, job.id}}
               end)

      refute Repo.get_by(CMS.Model.CommandReceipt, command_id: command)
      refute Repo.get(EventHub.Model.Event, source_id)
      refute Repo.get(Event, job_id)

      replacement = Ecto.UUID.generate()
      assert {:ok, _} = change(unquote(entry), community, view, attrs, editor, body, replacement)
      job = notice_job(replacement)
      set_channel(recipient, false, 1)
      set_channel(recipient, true, 2)
      assert {:ok, :pass} = deliver(job)
      assert {:ok, %{entries: []}} = Messaging.inbox_page(recipient.id, :mention, 10, nil)
    end
  end

  test "默认无直接提及的 Post 不登记 P1，编辑新增提及只登记原编辑发生" do
    {community, article, attrs, editor} = mock_article(:post)
    {:ok, recipient} = db_insert(:user)
    set_channel(recipient, true, 0)
    refute Repo.get_by(CMS.Model.PostPublication, target_ref: article.id)

    body =
      mock_body_bag(
        Jason.encode!([
          %{
            type: "p",
            id: "late-mention",
            children: [
              %{
                type: "mention",
                key: "user:#{recipient.login}",
                children: [%{text: recipient.login}]
              }
            ]
          }
        ])
      )

    command = Ecto.UUID.generate()
    assert {:ok, _} = change(:edit, community, article, attrs, editor, body, command)
    refute Repo.get_by(CMS.Model.PostPublication, target_ref: article.id)
    job = notice_job(command)

    assert Repo.get!(EventHub.Model.Event, job.resource_id).type ==
             "article_edit_mention_recorded"

    assert {:ok, :pass} = deliver(job)
    assert {:ok, %{entries: [_]}} = Messaging.inbox_page(recipient.id, :mention, 10, nil)
  end

  test "Post 隐藏时未达的首发提及缺期限保持悬置，已读历史可恢复" do
    {community, view, attrs, editor} = mock_article(:post)
    {:ok, history} = db_insert(:user)
    {:ok, pending} = db_insert(:user)
    set_channel(history, true, 0)
    set_channel(pending, true, 0)

    mentions =
      Enum.map([history, pending], fn user ->
        %{type: "mention", key: "user:#{user.login}", children: [%{text: user.login}]}
      end)

    body = mock_body_bag(Jason.encode!([%{type: "p", id: "m3", children: mentions}]))
    command = Ecto.UUID.generate()
    assert {:ok, _} = change(:publication, community, view, attrs, editor, body, command)
    operation = Repo.get_by!(CMS.Model.CommandReceipt, command_id: command).operation_ref

    jobs =
      Map.new(
        Repo.all_by(Event, operation_ref: operation, event: "article.inbox_delivery"),
        fn job ->
          event = Repo.get!(EventHub.Model.Event, job.resource_id)
          {event.payload["recipient_id"], job}
        end
      )

    assert map_size(jobs) == 2
    old = Map.fetch!(jobs, history.id)
    delayed = Map.fetch!(jobs, pending.id)
    assert {:ok, :pass} = deliver(old)

    assert {:ok, %{entries: [%{id: display, read_ref: ref}]}} =
             Messaging.inbox_page(history.id, :mention, 10, nil)

    assert {:ok, %{affected_count: 1}} = Messaging.confirm_inbox(history.id, ref)
    article = source_article(delayed)

    assert {:ok, item} =
             CMS.hide_community_trash(
               community.slug,
               :post,
               article.id,
               editor,
               Ecto.UUID.generate()
             )

    assert {:ok, :history} = CMS.Articles.MentionOutbox.deliver(old)
    assert {:ok, :pass} = deliver(delayed)
    delayed_origin = Repo.get!(EventHub.Model.Event, delayed.resource_id).payload["origin_ref"]

    assert Repo.get_by!(EventHub.Model.Event,
             type: "article_first_mention_suspended",
             business_key: Jason.encode!([delayed_origin, pending.id])
           )

    refute Repo.get_by(EventHub.Model.Event,
             type: "article_first_mention_suspended",
             business_key: Jason.encode!([delayed_origin, history.id])
           )

    assert {:ok, %{entries: []}} = Messaging.inbox_page(history.id, :mention, 10, nil)

    assert {:ok, _} =
             CMS.restore_community_trash(
               community.slug,
               :post,
               article.id,
               item.id,
               item.record_revision,
               editor,
               Ecto.UUID.generate()
             )

    assert {:ok, :suspended} = CMS.Articles.MentionOutbox.deliver(delayed)
    assert {:ok, %{entries: []}} = Messaging.inbox_page(pending.id, :mention, 10, nil)

    assert {:ok, %{entries: [%{id: ^display, read: true}]}} =
             Messaging.inbox_page(history.id, :mention, 10, nil)
  end

  defp with_wakeup(action) do
    previous = Application.get_env(:groupher_server, :env)
    Application.put_env(:groupher_server, :env, :dev)

    try do
      action.()
    after
      Application.put_env(:groupher_server, :env, previous)
    end
  end

  defp set_channel(recipient, enabled, generation) do
    assert {:ok, _} =
             Messaging.update_direct_preferences(recipient, Ecto.UUID.generate(), %{
               enabled: enabled,
               generation: generation
             })
  end

  defp notice_job(command) do
    operation = Repo.get_by!(CMS.Model.CommandReceipt, command_id: command).operation_ref
    Repo.get_by!(Event, operation_ref: operation, event: "article.inbox_delivery")
  end

  defp source_article(job) do
    stored = Repo.get!(EventHub.Model.Event, job.resource_id)

    case stored.payload do
      %{"article_ref" => article} ->
        Repo.get!(Article, article)

      %{"origin_ref" => id} ->
        Repo.get!(Article, Repo.get!(EventHub.Model.Event, id).payload["target_ref"])
    end
  end

  defp deliver(job) do
    Jobs.CMSMentionNotifier.perform(%Oban.Job{
      args: %{"event_id" => job.id},
      attempt: 1,
      max_attempts: 5
    })
  end

  defp change(:publication, community, _, attrs, editor, body, command) do
    attrs = attrs |> Map.delete(:body) |> Map.put(:body_bag, body)
    CMS.Articles.create_and_publish_article(community, :post, attrs, editor, command_id: command)
  end

  defp change(:edit, community, view, _, editor, body, command) do
    article = Repo.get!(Article, view.id)
    draft = Repo.get_by!(ArticleWorkingCopy, article_id: article.id, scope_type: :default)
    public = Repo.get!(ArticlePublic, article.id)

    assert {:ok, saved} =
             CMS.Articles.save_working_copy(
               article,
               community,
               draft.id,
               %{body_bag: body},
               draft.revision,
               editor,
               Ecto.UUID.generate()
             )

    CMS.Articles.publish_article(
      article,
      community,
      %{working_copy_id: draft.id, revision: saved.revision},
      public.snapshot_id,
      editor,
      command
    )
  end
end
