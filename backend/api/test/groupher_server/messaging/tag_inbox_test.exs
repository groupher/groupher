defmodule GroupherServer.Test.Messaging.TagInboxTest do
  @moduledoc "真实标签首次命中、独立站内理由及原范围读证。"
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{CMS, EventHub, Messaging, Repo, Search, Subs}
  alias CMS.Model.BindingInstance
  alias EventHub.Model.Event
  alias Subs.Model.Match

  setup do
    keys = [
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
    {:ok, actor} = db_insert(:user)
    {:ok, site} = mock_community(owner)
    {:ok, registry} = EventHub.live_registry(:post_subscriptions)
    %{owner: owner, actor: actor, site: site, registry: registry}
  end

  defp tag_notice(f, kind \\ :public) do
    {tag, topic, article, first} = tag_fixture(f, kind)
    condition = %{"field" => "tag", "op" => "in", "value" => [tag.slug, "second"]}

    query = %{
      "version" => 1,
      "communities" => [f.site.ref],
      "sources" => [%{"resource" => "artiment", "filter" => condition}]
    }

    request = %{
      action: :select,
      subscription_id: topic.subscription_id,
      revision: topic.revision,
      condition_id: 0,
      query: query
    }

    assert {:ok, %{current: [first_topic, second]}} =
             Subs.update_topic(f.site, f.actor, Ecto.UUID.generate(), request)

    assert {:ok, %{claims: initial}} = claim(f.registry, first.id)
    assert initial[topic.condition_id] == :skip
    refute Map.has_key?(initial, second.condition_id)

    command = Ecto.UUID.generate()
    assert {:ok, _} = CMS.Communities.set_tag(article, tag.id, f.owner, command)
    assert {:ok, _} = CMS.Communities.set_tag(article, tag.id, f.owner, command)

    event =
      Repo.get_by!(Event,
        type: "subs_post_topic_tags",
        business_key: Jason.encode!([first.payload["publication_ref"], 2])
      )

    assert {:ok, %{claims: claims}} = claim(f.registry, event.id)

    assert %Match{
             topic_revision: 1,
             topic_evidence: %{"coverage" => "tag_history", "tag_revision" => 2}
           } =
             match = claims[topic.condition_id]

    assert %Match{} = other = claims[second.condition_id]
    refute other.match_ref == match.match_ref
    assert other.source_event_id == match.source_event_id
    assert other.operation_ref == match.operation_ref
    assert other.occurred_at == match.occurred_at
    assert other.topic_evidence["tag_revision"] == match.topic_evidence["tag_revision"]

    assert {:ok, :eligible} =
             Repo.transact_result(fn -> Subs.TopicMatches.verify_delivery(other) end)

    assert match.source_event_id == event.id and match.occurrence_ref == event.id
    assert match.operation_ref == event.operation_ref and match.occurred_at == event.occurred_at
    assert match.selection_ref == first.payload["selection_ref"]
    assert match.topic_evidence["actor_id"] == f.owner.id
    assert match.topic_evidence["tag_digest"] == event.payload["tag_digest"]
    assert {:ok, %{claims: ^claims}} = claim(f.registry, first.id)
    assert {:ok, %{claims: ^claims}} = claim(f.registry, event.id)

    assert {:ok, :eligible} =
             Repo.transact_result(fn -> Subs.TopicMatches.verify_delivery(match) end)

    anchor = %{
      match_ref: match.match_ref,
      scope_ref: match.scope_ref,
      occurrence_type: :tag,
      occurrence_ref: event.operation_ref,
      actor_id: f.owner.id,
      occurred_at: event.occurred_at,
      generation: match.channel_generation
    }

    verify = fn value ->
      Repo.transact_result(fn ->
        Subs.verify_post_topic_reads_in_transaction(f.actor.id, [value])
      end)
    end

    assert {:ok, rows} = verify.(anchor)
    assert rows[match.match_ref].eligibility == :eligible
    assert {:error, :topic_unverified} = verify.(%{anchor | occurrence_type: :edit})
    assert {:error, :topic_unverified} = verify.(%{anchor | occurrence_ref: event.id})

    deliver = fn original ->
      item =
        Repo.get_by!(Event, type: "subs_post_topic_matched", suboperation_ref: original.match_ref)

      Repo.transact_result(fn ->
        Subs.TopicInbox.reconcile_in_transaction(f.registry, item.id)
      end)
    end

    assert {:ok, :notification} = deliver.(other)
    assert {:ok, :notification} = deliver.(match)
    assert {:ok, :notification} = deliver.(other)

    assert {:ok, %{entries: [%{id: display, read_ref: ref}]}} =
             Messaging.inbox_page(f.actor.id, :notification, 10, nil)

    assert {:ok, %{entries: []}} = Messaging.inbox_page(f.actor.id, :mention, 10, nil)
    assert {:ok, %{unread_total_count: 1}} = Messaging.inbox_summary(f.actor.id)
    assert {:ok, %{url: url}} = Messaging.inbox_detail(f.actor.id, to_string(display))
    assert url =~ "/#{f.site.slug}/post/"
    assert {:error, _} = Messaging.inbox_detail(f.owner.id, to_string(display))
    assert {:error, _} = Messaging.confirm_inbox(f.owner.id, ref)

    reasons = fn ->
      Repo.all(
        from(n in "notice_facts",
          join: r in "notice_reasons",
          on: n.id == r.notice_id,
          where: n.recipient_id == ^f.actor.id and n.occurrence_ref == ^event.operation_ref,
          where: n.scope_ref == ^match.scope_ref and n.occurrence_type == "tag",
          where: r.type == "subscription" and is_nil(r.revoked_at),
          select: r.instance_ref
        ),
        prefix: "messaging"
      )
      |> MapSet.new()
    end

    assert reasons.() == MapSet.new([match.match_ref, other.match_ref])

    %{
      tag: tag,
      article: article,
      first_topic: first_topic,
      match: match,
      other: other,
      deliver: deliver,
      display: display,
      ref: ref,
      reasons: reasons,
      event: event,
      topic: topic,
      second: second,
      verify: verify,
      anchor: anchor
    }
  end

  test "原收件人可标读，撤销后只保留已读历史", f do
    %{
      first_topic: first_topic,
      match: match,
      other: other,
      deliver: deliver,
      display: display,
      ref: ref,
      reasons: reasons
    } = tag_notice(f)

    assert {:ok, %{affected_count: 1}} = Messaging.confirm_inbox(f.actor.id, ref)
    assert {:ok, %{unread_total_count: 0}} = Messaging.inbox_summary(f.actor.id)
    cancel(f, first_topic)
    assert {:ok, :withdrawn} = deliver.(match)
    assert reasons.() == MapSet.new([other.match_ref])

    assert {:ok, %{entries: [%{id: ^display}]}} =
             Messaging.inbox_page(f.actor.id, :notification, 10, nil)

    assert {:ok, _} = Messaging.inbox_detail(f.actor.id, to_string(display))
  end

  test "私有标签与正文共同命中，原成员撤权重入后拒绝旧未读通知", f do
    private_revocation(f, :unread)
  end

  test "私有标签通知已标读也不能跨成员实例读取", f do
    private_revocation(f, :read)
  end

  defp private_revocation(f, state) do
    private = %{action: :private, member_id: 0, user_id: 0, boundary: 0}

    assert {:ok, %{boundary: 1}} =
             CMS.update_private_membership(f.site, f.owner, Ecto.UUID.generate(), private)

    grant = %{private | action: :grant, user_id: f.actor.id, boundary: 1}

    assert {:ok, %{receipt: %{"member_id" => member}, boundary: 2}} =
             CMS.update_private_membership(f.site, f.owner, Ecto.UUID.generate(), grant)

    notice = tag_notice(f, :private)
    assert %Match{member_id: ^member, private_boundary: 2} = notice.match
    assert %Match{member_id: ^member, private_boundary: 2} = notice.other
    assert notice.match.topic_evidence["source"] == "private_snapshot"
    assert is_binary(notice.match.topic_evidence["body_hash"])

    if state == :read do
      assert {:ok, %{affected_count: 1}} = Messaging.confirm_inbox(f.actor.id, notice.ref)
      assert {:ok, %{unread_total_count: 0}} = Messaging.inbox_summary(f.actor.id)
    end

    revoke = %{grant | action: :revoke, member_id: member, boundary: 2}

    assert {:ok, %{boundary: 3}} =
             CMS.update_private_membership(f.site, f.owner, Ecto.UUID.generate(), revoke)

    assert_hidden(f, notice)

    assert {:ok, %{receipt: %{"member_id" => renewed}, boundary: 4}} =
             CMS.update_private_membership(f.site, f.owner, Ecto.UUID.generate(), %{
               grant
               | boundary: 3
             })

    refute renewed == member
    assert_hidden(f, notice)
    assert {:ok, :withdrawn} = notice.deliver.(notice.match)
    assert {:ok, :withdrawn} = notice.deliver.(notice.other)
    assert notice.reasons.() == MapSet.new()
    assert_hidden(f, notice)
  end

  defp assert_hidden(f, notice) do
    assert {:ok, %{entries: []}} = Messaging.inbox_page(f.actor.id, :notification, 10, nil)
    assert {:error, _} = Messaging.inbox_detail(f.actor.id, to_string(notice.display))
    assert {:error, _} = Messaging.confirm_inbox(f.actor.id, notice.ref)
  end

  defp cancel(f, first_topic) do
    cancel = %{
      action: :cancel,
      subscription_id: first_topic.subscription_id,
      revision: first_topic.revision,
      condition_id: first_topic.condition_id,
      query: nil
    }

    assert {:ok, %{current: [_]}} =
             Subs.update_topic(f.site, f.actor, Ecto.UUID.generate(), cancel)
  end

  test "标签首次命中按原操作合并独立订阅，撤销和重放不复活", f do
    %{
      tag: tag,
      article: article,
      first_topic: first_topic,
      match: match,
      other: other,
      deliver: deliver,
      display: display,
      reasons: reasons,
      event: event,
      topic: topic,
      second: second,
      verify: verify,
      anchor: anchor
    } = tag_notice(f)

    cancel(f, first_topic)
    assert {:ok, :withdrawn} = deliver.(match)
    assert reasons.() == MapSet.new([other.match_ref])

    assert {:ok, %{entries: [%{id: ^display, read_ref: current}]}} =
             Messaging.inbox_page(f.actor.id, :notification, 10, nil)

    assert {:ok, _} = Messaging.inbox_detail(f.actor.id, to_string(display))
    assert {:ok, _} = CMS.Communities.unset_tag(article, tag.id, f.owner, Ecto.UUID.generate())
    assert {:ok, %{entries: []}} = Messaging.inbox_page(f.actor.id, :notification, 10, nil)
    assert {:error, _} = Messaging.inbox_detail(f.actor.id, to_string(display))
    assert {:error, _} = Messaging.confirm_inbox(f.actor.id, current)

    assert {:ok, :suspended} =
             Repo.transact_result(fn -> Subs.TopicMatches.verify_delivery(other) end)

    assert {:ok, rows} = verify.(%{anchor | match_ref: other.match_ref})
    assert rows[other.match_ref].eligibility == :suspended
    assert {:ok, _} = CMS.Communities.set_tag(article, tag.id, f.owner, Ecto.UUID.generate())
    assert {:ok, %{claims: latest}} = claim(f.registry, event.id)
    assert latest[topic.condition_id] in [:skip, nil]
    assert latest[second.condition_id] == :skip
    assert {:ok, rows} = verify.(%{anchor | match_ref: other.match_ref})
    assert rows[other.match_ref].eligibility == :suspended
    assert {:ok, :suspended} = deliver.(other)
    assert {:ok, %{entries: []}} = Messaging.inbox_page(f.actor.id, :notification, 10, nil)
    assert Repo.get_by!(Match, condition_id: topic.condition_id).match_ref == match.match_ref

    assert {:ok, _} =
             CMS.Dashboard.update_for_operations(
               f.site,
               :enable,
               %{post: false},
               Ecto.UUID.generate()
             )

    assert {:ok, :terminated} =
             Repo.transact_result(fn -> Subs.TopicMatches.verify_delivery(other) end)

    assert {:ok, :withdrawn} = deliver.(other)
    assert reasons.() == MapSet.new()
    assert {:ok, %{entries: []}} = Messaging.inbox_page(f.actor.id, :notification, 10, nil)
  end

  defp tag_fixture(f, kind) do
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

    query = if kind == :private, do: Map.put(query, "text", "Docker"), else: query
    request = %{action: :select, subscription_id: 0, revision: 0, condition_id: 0, query: query}

    assert {:ok, %{current: [topic]}} =
             Subs.update_topic(f.site, f.actor, Ecto.UUID.generate(), request)

    attrs =
      mock_attrs(:post, %{
        community_id: f.site.id,
        author: %{user: f.owner},
        community_tags: []
      })

    attrs =
      if kind == :private do
        attrs
        |> Map.delete(:body)
        |> Map.put(:body_bag, mock_body_bag(mock_rich_text("Docker ready")))
      else
        attrs
      end

    assert {:ok, %{article: article}} =
             CMS.Articles.create_and_publish_article(f.site, :post, attrs, f.owner,
               command_id: Ecto.UUID.generate()
             )

    binding = Repo.get_by!(BindingInstance, article_id: article.id, community_id: f.site.id)

    if kind == :private do
      assert {:ok, {_, [%{state: :withdrawn} = resource]}} =
               Repo.transact_result(fn -> CMS.search_rebuild_batch({binding, :post}, nil, 10) end)

      assert {:ok, _} = Search.persist_documents([resource])
    end

    first =
      Repo.get_by!(Event,
        type: "subs_post_topic_selection",
        business_key: key(binding.id, article.id)
      )

    {tag, topic, article, first}
  end

  defp claim(registry, id) do
    Repo.transact_result(fn -> Subs.claim_topic_page_in_transaction(registry, id, 0) end)
  end

  defp key(scope, target, snapshot \\ nil) do
    fact = Repo.get_by!(CMS.Model.PostPublication, scope_ref: scope, target_ref: target)

    selection =
      Repo.get_by!(CMS.Model.ArticleEvent,
        article_id: target,
        type: :publish,
        after_snapshot_id: snapshot || fact.selection_ref
      )

    Jason.encode!([fact.occurrence_ref, selection.sequence])
  end
end
