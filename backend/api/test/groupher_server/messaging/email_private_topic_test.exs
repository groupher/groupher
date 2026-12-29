defmodule GroupherServer.Test.Messaging.EmailPrivateTopicTest do
  @moduledoc "私有选版原发生、独立邮件渠道与隔离受理。"
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, EventHub, Messaging, Repo, Search, Subs}
  alias CMS.Model.{ArticleWorkingCopy, BindingInstance}
  alias EventHub.Model.Event
  alias Messaging.{DeliveryProvider, DeliveryStore, EmailWorker}

  setup do
    keys = [
      :email_delivery,
      :event_hub_live_scopes,
      :event_hub_live_topics,
      :search_writer_target,
      :post_subscription_recovery_seconds
    ]

    original = Map.new(keys, &{&1, Application.fetch_env(:groupher_server, &1)})

    on_exit(fn ->
      for {key, value} <- original do
        case value do
          :error -> Application.delete_env(:groupher_server, key)
          {:ok, setting} -> Application.put_env(:groupher_server, key, setting)
        end
      end

      EventHub.install_registry!()
    end)

    Application.put_env(:groupher_server, :event_hub_live_scopes, [
      :direct_mentions,
      :post_subscriptions,
      :search
    ])

    Application.put_env(:groupher_server, :event_hub_live_topics, true)
    EventHub.install_registry!()
    target = %{provider: "isolated", account: "topic", environment: "test", index: "artiments"}
    assert {:ok, state} = Search.IndexOwnership.bind(target, Ecto.UUID.generate())
    Application.put_env(:groupher_server, :search_writer_target, Map.put(target, :generation, 1))
    # 单项沙箱仅验证已接管查询，独立写权切换由 Search 验收。
    Repo.update!(Ecto.Changeset.change(state, mode: :owned))

    {:ok, owner} = db_insert(:user)
    {:ok, actor} = db_insert(:user, %{email: "private-topic@example.invalid"})
    {:ok, ledger} = DeliveryProvider.start_link()

    Application.put_env(:groupher_server, :email_delivery, %{
      enabled: true,
      provider: "isolated",
      account: Ecto.UUID.generate(),
      credential: "local",
      ledger: ledger,
      sink: self()
    })

    assert {:ok, _} = Messaging.request_email_verification(actor.id)
    assert_receive {:email_verification, "private-topic@example.invalid", token}
    assert {:ok, %{revision: revision}} = Messaging.confirm_email_verification(actor.id, token)
    assert {:ok, _} = Messaging.update_email_preferences(actor.id, true, revision)
    {:ok, site} = mock_community(owner)
    {:ok, registry} = EventHub.live_registry(:post_subscriptions)
    %{owner: owner, actor: actor, site: site, registry: registry, ledger: ledger}
  end

  test "私有话题编辑仅原提及授权邮件，断连后受理回调与重放不重复", f do
    private_edit(f, true)
    assert {:ok, %{entries: [_]}} = Messaging.inbox_page(f.actor.id, :mention, 10, nil)
    assert {:ok, [id]} = DeliveryStore.scan_due(f.actor.id, System.system_time(:second), 10)

    assert {:ok, %{identity: identity, state: :unknown, items: [^id]}} =
             EmailWorker.run_once(f.actor.id, :disconnect)

    assert_receive {:email_delivery, "private-topic@example.invalid", message}
    assert message.reauthorize_path == "/inbox"
    refute String.contains?(message.body, "Docker")

    assert {:ok, event} =
             DeliveryProvider.issue(f.ledger, identity, "private-accepted", :accepted)

    assert {:error, :event_mismatch} =
             DeliveryProvider.callback(f.ledger, %{event | type: :failed})

    assert {:ok, %{state: :confirmed}} = DeliveryProvider.callback(f.ledger, event)
    assert {:ok, %{state: :confirmed}} = DeliveryProvider.callback(f.ledger, event)
    assert {:ok, late} = DeliveryProvider.issue(f.ledger, identity, "late-failure", :failed)
    assert {:ok, %{state: :confirmed}} = DeliveryProvider.callback(f.ledger, late)
    assert {:ok, []} = EmailWorker.reconcile_page(0, 10)
    assert {:ok, :idle} = EmailWorker.run_once(f.actor.id, :accept)
    refute_received {:email_delivery, _, _}
  end

  test "私有邮件未知且供应商查无记录，原请求冻结不重发", f do
    private_edit(f, true)

    assert {:ok, %{state: :unknown, identity: identity}} =
             EmailWorker.run_once(f.actor.id, :unknown)

    assert {:ok, [{_, {:ok, %{state: :unknown, identity: ^identity}}}]} =
             EmailWorker.reconcile_page(0, 10)

    assert {:ok, :idle} = EmailWorker.run_once(f.actor.id, :accept)
    assert {:ok, %{state: :unknown, started: true}} = DeliveryStore.proof(identity)
    refute_received {:email_delivery, _, _}
  end

  test "私有编辑提及仅邮件，未启用站内也不依赖展示行", f do
    assert {:ok, _} =
             Messaging.update_direct_preferences(f.actor, Ecto.UUID.generate(), %{
               enabled: false,
               generation: 0
             })

    private_edit(f, false)
    assert {:ok, %{entries: []}} = Messaging.inbox_page(f.actor.id, :mention, 10, nil)
    assert {:ok, %{state: :confirmed}} = EmailWorker.run_once(f.actor.id, :accept)
    assert_receive {:email_delivery, "private-topic@example.invalid", _}
  end

  test "私有成员撤销再加入，旧实例拒绝首次投递", f do
    %{grant: grant, member: member} = private_edit(f, true)

    assert {:ok, :rejoined} = rejoin(f, grant, member)

    assert {:ok, :skipped} = EmailWorker.run_once(f.actor.id, :accept)
    assert {:ok, :idle} = EmailWorker.run_once(f.actor.id, :accept)
    refute_received {:email_delivery, _, _}
  end

  test "私有编辑尚未投递时回收恢复，原提及邮件只领取一次", f do
    Application.put_env(:groupher_server, :post_subscription_recovery_seconds, 120)
    EventHub.install_registry!()
    %{article: article, match: match} = private_edit(f, :pending)
    assert {:ok, :idle} = EmailWorker.run_once(f.actor.id, :accept)
    assert {:ok, item} = CMS.Articles.trash(article, f.owner, community: f.site)

    assert {:ok, _} =
             CMS.Articles.restore_trashed_receipt(item.hash_id, f.owner,
               command_id: Ecto.UUID.generate(),
               community_id: f.site.id,
               thread: :post
             )

    page = Repo.get_by!(Event, type: "subs_post_topic_restore_page", suboperation_ref: "first")
    recover(f, page)

    delivery =
      Repo.get_by!(Event,
        type: "subs_post_topic_restore_match",
        suboperation_ref: match.match_ref
      )

    recover(f, delivery)
    assert {:ok, %{state: :confirmed}} = EmailWorker.run_once(f.actor.id, :accept)
    assert_receive {:email_delivery, "private-topic@example.invalid", _}

    assert {:ok, event} =
             EventHub.source_event(f.registry, delivery.id, :subs_post_topic_restore_match, 1)

    assert {:ok, :completed} = Repo.transact_result(fn -> Subs.TopicScan.handle(event, nil) end)
    assert {:ok, :idle} = EmailWorker.run_once(f.actor.id, :accept)
    refute_received {:email_delivery, _, _}
  end

  defp recover(f, row) do
    assert {:ok, _} = EventHub.handoff(f.registry, row.id, %{})

    work =
      Repo.get_by!(EventHub.Model.WorkItem,
        event_id: row.id,
        listener_key: "controlled_topic_scan"
      )

    assert {:ok, claim} = EventHub.WorkItems.claim(work.id)

    assert {:ok, [%{status: :completed}]} =
             EventHub.Runner.run(f.registry, :controlled_topic_scan, [claim])
  end

  test "私有正文无提及，话题本人原授权只受理一次", f do
    %{match: match} = private_edit(f, :topic_email)

    assert {:ok, _} =
             Repo.transact_result(fn ->
               Subs.email_delivery_in_transaction(match.match_ref, f.actor.id)
             end)

    assert {:ok, %{entries: []}} = Messaging.inbox_page(f.actor.id, :mention, 10, nil)
    assert {:ok, %{state: :confirmed}} = EmailWorker.run_once(f.actor.id, :accept)
    assert_receive {:email_delivery, "private-topic@example.invalid", message}
    refute String.contains?(message.body, "Docker")
    assert {:ok, :idle} = EmailWorker.run_once(f.actor.id, :accept)
    refute_received {:email_delivery, _, _}
  end

  test "私有话题邮件关闭重开不追认旧 Match", f do
    %{match: match, topic: topic} = private_edit(f, :topic_email)
    disabled = channel(f, topic, :disable_email)
    refute disabled.email_enabled
    assert channel(f, disabled, :enable_email).email_enabled

    assert {:error, :email_not_authorized} =
             Repo.transact_result(fn ->
               Subs.email_delivery_in_transaction(match.match_ref, f.actor.id)
             end)

    assert {:ok, :skipped} = EmailWorker.run_once(f.actor.id, :accept)
    assert {:ok, :idle} = EmailWorker.run_once(f.actor.id, :accept)
    refute_received {:email_delivery, _, _}
  end

  test "独立标签命中冻结本人邮件授权，重放不追认关闭后的原凭据", f do
    {match, topic, event, _, _} = tag_match(f)
    source = {:subscription, match.match_ref, match.scope_ref}

    verify = fn ->
      Repo.transact_result(fn ->
        Subs.email_delivery_in_transaction(match.match_ref, f.actor.id)
      end)
    end

    assert {:ok, %{condition_id: condition}} = verify.()
    assert condition == topic.condition_id

    assert {:ok, {generation, generation}} =
             Repo.transact_result(fn ->
               Messaging.email_source_channel_in_transaction(f.actor.id, source)
             end)

    assert generation > 0

    assert {:ok, nil} =
             Repo.transact_result(fn ->
               Messaging.email_source_channel_in_transaction(f.owner.id, source)
             end)

    assert {:ok, %{claims: claims}} = claim(f.registry, event.id)
    assert claims[topic.condition_id].match_ref == match.match_ref
    disabled = channel(f, topic, :disable_email)
    assert channel(f, disabled, :enable_email).email_enabled
    assert {:error, :email_not_authorized} = verify.()
    refute_received {:email_delivery, _, _}
  end

  test "标签原发生的邮件单独受理，重放不产生第二次投递", f do
    {match, _, _, _, _} = tag_match(f)
    confirm_tag(f, match)
  end

  defp confirm_tag(f, match) do
    replay = project_tag(f, match)
    assert {:ok, :notification} = replay.()
    assert {:ok, %{entries: []}} = Messaging.inbox_page(f.actor.id, :mention, 10, nil)
    assert {:ok, [id]} = DeliveryStore.scan_due(f.actor.id, System.system_time(:second), 10)
    assert {:ok, %{items: [^id], state: :confirmed}} = EmailWorker.run_once(f.actor.id, :accept)
    assert_receive {:email_delivery, "private-topic@example.invalid", message}
    assert message.reauthorize_path == "/inbox"
    assert {:ok, :notification} = replay.()
    assert {:ok, :idle} = EmailWorker.run_once(f.actor.id, :accept)
    refute_received {:email_delivery, _, _}
  end

  test "标签取消再恢复不复活已失配的原邮件投递", f do
    {match, _, _, article, tag} = tag_match(f)
    assert {:ok, :notification} = project_tag(f, match).()
    assert {:ok, _} = CMS.Communities.unset_tag(article, tag.id, f.owner, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Communities.set_tag(article, tag.id, f.owner, Ecto.UUID.generate())
    assert {:ok, :skipped} = EmailWorker.run_once(f.actor.id, :accept)
    assert {:ok, :idle} = EmailWorker.run_once(f.actor.id, :accept)
    refute_received {:email_delivery, _, _}
  end

  defp project_tag(f, match) do
    event =
      Repo.get_by!(Event, type: "subs_post_topic_matched", suboperation_ref: match.match_ref)

    fn ->
      Repo.transact_result(fn ->
        Subs.TopicInbox.reconcile_in_transaction(f.registry, event.id)
      end)
    end
  end

  test "私有正文与标签首次交集仅确认一次邮件", f do
    grant_private(f)
    {match, _, _, _, _} = tag_match(f, :private)
    assert match.private_boundary == 2
    assert match.member_id
    confirm_tag(f, match)
  end

  test "私有混合标签邮件待投递时撤权重入拒绝旧资格", f do
    {grant, member} = grant_private(f)
    {match, _, _, _, _} = tag_match(f, :private)
    assert match.member_id == member
    assert {:ok, :notification} = project_tag(f, match).()
    assert {:ok, :rejoined} = rejoin(f, grant, member)

    assert {:error, :email_not_authorized} =
             Repo.transact_result(fn ->
               Subs.email_delivery_in_transaction(match.match_ref, f.actor.id)
             end)

    assert {:ok, :skipped} = EmailWorker.run_once(f.actor.id, :accept)
    assert {:ok, :idle} = EmailWorker.run_once(f.actor.id, :accept)
    refute_received {:email_delivery, _, _}
  end

  defp tag_match(f, visibility \\ :public) do
    assert {:ok, tag} =
             CMS.Communities.create_tag(
               f.site,
               :post,
               mock_attrs(:community_tag),
               f.owner,
               Ecto.UUID.generate()
             )

    query = %{
      "version" => 1,
      "communities" => [f.site.ref],
      "sources" => [
        %{
          "resource" => "artiment",
          "filter" => %{"field" => "tag", "op" => "eq", "value" => tag.slug}
        }
      ]
    }

    query = if visibility == :private, do: Map.put(query, "text", "Docker"), else: query
    request = %{action: :select, subscription_id: 0, revision: 0, condition_id: 0, query: query}

    assert {:ok, %{current: [topic]}} =
             Subs.update_topic(f.site, f.actor, Ecto.UUID.generate(), request)

    topic = channel(f, topic, :enable_email)

    attrs =
      mock_attrs(:post, %{community_id: f.site.id, author: %{user: f.owner}, community_tags: []})

    article =
      case visibility do
        :public ->
          assert {:ok, article} = create_published_article(f.site, :post, attrs, f.owner)
          article

        :private ->
          attrs =
            attrs
            |> Map.delete(:body)
            |> Map.put(:body_bag, mock_body_bag(mock_rich_text("Docker ready")))

          assert {:ok, %{article: article}} =
                   CMS.Articles.create_and_publish_article(f.site, :post, attrs, f.owner,
                     command_id: Ecto.UUID.generate()
                   )

          article
      end

    first = Repo.get_by!(CMS.Model.PostPublication, target_ref: article.id)
    command = Ecto.UUID.generate()
    assert {:ok, _} = CMS.Communities.set_tag(article, tag.id, f.owner, command)
    assert {:ok, _} = CMS.Communities.set_tag(article, tag.id, f.owner, command)

    event =
      Repo.get_by!(Event,
        type: "subs_post_topic_tags",
        business_key: Jason.encode!([first.occurrence_ref, 2])
      )

    assert {:ok, %{claims: claims}} = claim(f.registry, event.id)
    match = claims[topic.condition_id]
    assert match.source_event_id == event.id
    assert match.operation_ref == event.operation_ref
    assert match.occurred_at == event.occurred_at
    assert match.topic_evidence["actor_id"] == f.owner.id
    assert match.topic_evidence["tag_revision"] == 2
    {match, topic, event, article, tag}
  end

  defp channel(f, topic, action) do
    assert {:ok, %{current: [current]}} =
             Subs.update_topic(f.site, f.actor, Ecto.UUID.generate(), %{
               action: action,
               subscription_id: topic.subscription_id,
               condition_id: topic.condition_id,
               revision: topic.revision,
               query: nil
             })

    current
  end

  defp grant_private(f) do
    initial = %{action: :private, member_id: 0, user_id: 0, boundary: 0}

    assert {:ok, %{boundary: 1}} =
             CMS.update_private_membership(f.site, f.owner, Ecto.UUID.generate(), initial)

    grant = %{initial | action: :grant, user_id: f.actor.id, boundary: 1}

    assert {:ok, %{receipt: %{"member_id" => member}, boundary: 2}} =
             CMS.update_private_membership(f.site, f.owner, Ecto.UUID.generate(), grant)

    {grant, member}
  end

  defp rejoin(f, grant, member) do
    assert {:ok, _} =
             CMS.update_private_membership(f.site, f.owner, Ecto.UUID.generate(), %{
               grant
               | action: :revoke,
                 member_id: member,
                 boundary: 2
             })

    assert {:ok, _} =
             CMS.update_private_membership(f.site, f.owner, Ecto.UUID.generate(), %{
               grant
               | boundary: 3
             })

    {:ok, :rejoined}
  end

  defp private_edit(f, with_topic) do
    {grant, member} = grant_private(f)

    topic = if with_topic, do: subscribe(f)
    topic = if with_topic == :topic_email, do: channel(f, topic, :enable_email), else: topic

    attrs =
      mock_attrs(:post, %{community_id: f.site.id, author: %{user: f.owner}, title: "Release"})

    attrs =
      attrs |> Map.delete(:body) |> Map.put(:body_bag, mock_body_bag(mock_rich_text("initial")))

    assert {:ok, %{article: article}} =
             CMS.Articles.create_and_publish_article(f.site, :post, attrs, f.owner,
               command_id: Ecto.UUID.generate()
             )

    original = Repo.get_by!(CMS.Model.PostPublication, target_ref: article.id)
    assert original.private_boundary == 2
    binding = Repo.get_by!(BindingInstance, article_id: article.id, community_id: f.site.id)
    assert %{state: :withdrawn} = index(binding)

    body =
      mock_body_bag(
        Jason.encode!([
          %{
            type: "p",
            id: "m1",
            children: [
              %{text: "Docker "},
              %{type: "mention", key: "user:#{f.actor.login}", children: [%{text: f.actor.login}]}
            ]
          }
        ])
      )

    body = if with_topic == :topic_email, do: mock_body_bag(mock_rich_text("Docker")), else: body
    {public, edit} = edit_body(f, article, binding, original.selection_ref, body)

    assert %{state: :withdrawn} = index(binding)
    assert {:ok, %{claims: claims}} = claim(f.registry, edit.id)

    if with_topic == :topic_email do
      match = claims[topic.condition_id]

      event =
        Repo.get_by!(Event, type: "subs_post_topic_matched", suboperation_ref: match.match_ref)

      assert {:ok, :notification} =
               Repo.transact_result(fn ->
                 Subs.TopicInbox.reconcile_in_transaction(f.registry, event.id)
               end)
    else
      if with_topic != :pending, do: deliver(f, edit, public, topic, claims, member)
    end

    %{
      grant: grant,
      member: member,
      article: article,
      topic: topic,
      match: topic && claims[topic.condition_id]
    }
  end

  defp deliver(f, edit, public, topic, claims, member) do
    mention =
      Repo.get_by!(Event,
        type: "article_edit_mention_recorded",
        operation_ref: edit.operation_ref
      )

    {:ok, direct_registry} = EventHub.live_registry(:direct_mentions)

    {:ok, original_mention} =
      EventHub.source_event(direct_registry, mention.id, :article_edit_mention_recorded, 1)

    assert DateTime.compare(original_mention.meta.occurred_at, public.updated_at) == :eq
    assert DateTime.compare(edit.occurred_at, public.updated_at) == :eq

    assert {:ok, :completed} =
             Repo.transact_result(fn ->
               CMS.Articles.EditMention.handle(original_mention, %{item_key: "main"})
             end)

    if topic do
      match = claims[topic.condition_id]
      assert match.member_id == member
      assert match.selection_ref == public.snapshot_id

      assert {:error, :email_not_authorized} =
               Repo.transact_result(fn ->
                 Subs.email_delivery_in_transaction(match.match_ref, f.actor.id)
               end)

      topic_event =
        Repo.get_by!(Event, type: "subs_post_topic_matched", suboperation_ref: match.match_ref)

      assert {:ok, :mention} =
               Repo.transact_result(fn ->
                 Subs.TopicInbox.reconcile_in_transaction(f.registry, topic_event.id)
               end)
    end
  end

  defp subscribe(f) do
    rule = %{
      "version" => 1,
      "communities" => [f.site.ref],
      "text" => "Docker",
      "sources" => [
        %{
          "resource" => "artiment",
          "filter" => %{"field" => "thread", "op" => "eq", "value" => "post"}
        }
      ]
    }

    select = %{action: :select, subscription_id: 0, revision: 0, condition_id: 0, query: rule}

    assert {:ok, %{current: [topic]}} =
             Subs.update_topic(f.site, f.actor, Ecto.UUID.generate(), select)

    topic
  end

  defp edit_body(f, article, binding, original_snapshot, body) do
    copy = Repo.get_by!(ArticleWorkingCopy, article_id: article.id, scope_type: :default)

    assert {:ok, saved} =
             CMS.Articles.save_working_copy(
               article,
               f.site,
               copy.id,
               %{body_bag: body},
               copy.revision,
               f.owner,
               Ecto.UUID.generate()
             )

    assert {:ok, _} =
             CMS.Gate.RateLimit.Publish.mock_publish_throttle_attr(
               :last_publish_time,
               f.owner,
               minutes: -60
             )

    assert {:ok, %{public: public}} =
             CMS.Articles.publish_article(
               article,
               f.site,
               %{working_copy_id: copy.id, revision: saved.revision},
               original_snapshot,
               f.owner,
               Ecto.UUID.generate()
             )

    edit =
      Repo.get_by!(Event,
        type: "subs_post_topic_selection",
        business_key: key(binding.id, article.id, public.snapshot_id)
      )

    {public, edit}
  end

  defp claim(registry, id) do
    Repo.transact_result(fn -> Subs.claim_topic_page_in_transaction(registry, id, 0) end)
  end

  defp index(binding) do
    assert {:ok, {_, [resource]}} =
             Repo.transact_result(fn -> CMS.search_rebuild_batch({binding, :post}, nil, 10) end)

    assert {:ok, _} = Search.persist_documents([resource])
    resource
  end

  defp key(scope, target, snapshot) do
    fact = Repo.get_by!(CMS.Model.PostPublication, scope_ref: scope, target_ref: target)

    selection =
      Repo.get_by!(CMS.Model.ArticleEvent,
        article_id: target,
        type: :publish,
        after_snapshot_id: snapshot
      )

    Jason.encode!([fact.occurrence_ref, selection.sequence])
  end
end
