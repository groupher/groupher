defmodule GroupherServer.Test.Subs.TopicEditTest do
  @moduledoc "正式选版与原版本索引的联合功能回归。"
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{CMS, EventHub, Repo, Search, Subs}
  alias CMS.Model.{ArticleWorkingCopy, BindingInstance}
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

  test "真实绑定标签撤下再恢复不能复活原首发理由", f do
    {tag, topic, article, first} = tag_fixture(f, true)

    assert {:ok, %{claims: claims}} = claim(f.registry, first.id)

    assert %Match{topic_revision: 1, topic_evidence: %{"tag_revision" => 1}} =
             match = claims[topic.condition_id]

    assert {:ok, :eligible} =
             Repo.transact_result(fn -> Subs.TopicMatches.verify_delivery(match) end)

    anchor = %{
      match_ref: match.match_ref,
      scope_ref: match.scope_ref,
      occurrence_ref: match.occurrence_ref,
      actor_id: f.owner.id,
      occurred_at: match.occurred_at,
      generation: match.channel_generation
    }

    read = fn ->
      assert {:ok, results} =
               Repo.transact_result(fn ->
                 Subs.verify_post_topic_reads_in_transaction(f.actor.id, [anchor])
               end)

      results[match.match_ref].eligibility
    end

    assert read.() == :eligible

    for {command, revision, expected} <- [
          {&CMS.Communities.unset_tag/4, 2, :skip},
          {&CMS.Communities.set_tag/4, 3, :skip}
        ] do
      operation = Ecto.UUID.generate()
      assert {:ok, _} = command.(article, tag.id, f.owner, operation)
      assert {:ok, _} = command.(article, tag.id, f.owner, operation)

      event =
        Repo.get_by!(Event,
          type: "subs_post_topic_tags",
          business_key: Jason.encode!([first.payload["publication_ref"], revision])
        )

      assert {:ok, %{claims: current}} = claim(f.registry, event.id)
      assert current[topic.condition_id] == expected
      assert {:ok, %{claims: ^current}} = claim(f.registry, first.id)

      assert {:ok, status} =
               Repo.transact_result(fn -> Subs.TopicMatches.verify_delivery(match) end)

      assert status in [:suspended, :pending]
      assert read.() == status
    end

    assert Repo.get_by!(Match, condition_id: topic.condition_id).match_ref == match.match_ref
  end

  test "标签首次命中使用变更原发生与独立读证，重放不重复", f do
    {tag, topic, article, first} = tag_fixture(f, false)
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

    assert {:ok, %{current: [_, second]}} =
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
      read_tag_only(f.actor.id, value)
    end

    assert {:ok, rows} = verify.(anchor)
    assert rows[match.match_ref].eligibility == :eligible
    assert {:error, :topic_unverified} = verify.(%{anchor | occurrence_type: :edit})
    assert {:error, :topic_unverified} = verify.(%{anchor | occurrence_ref: event.id})
    assert {:ok, _} = CMS.Communities.unset_tag(article, tag.id, f.owner, Ecto.UUID.generate())

    assert {:ok, :suspended} =
             Repo.transact_result(fn -> Subs.TopicMatches.verify_delivery(match) end)

    assert {:ok, rows} = verify.(anchor)
    assert rows[match.match_ref].eligibility == :suspended
    assert {:ok, _} = CMS.Communities.set_tag(article, tag.id, f.owner, Ecto.UUID.generate())
    assert {:ok, %{claims: latest}} = claim(f.registry, event.id)
    assert latest[topic.condition_id] == :skip
    assert latest[second.condition_id] == :skip
    assert {:ok, rows} = verify.(anchor)
    assert rows[match.match_ref].eligibility == :suspended
    assert Repo.get_by!(Match, condition_id: topic.condition_id).match_ref == match.match_ref

    assert {:ok, _} =
             CMS.Dashboard.update_for_operations(
               f.site,
               :enable,
               %{post: false},
               Ecto.UUID.generate()
             )

    assert {:ok, :terminated} =
             Repo.transact_result(fn -> Subs.TopicMatches.verify_delivery(match) end)
  end

  test "公开标签全文等待索引，后续连续命中保留原标签事件", f do
    {tag, topic, article, first} = tag_fixture(f, false, "Docker")
    binding = Repo.get_by!(BindingInstance, article_id: article.id, community_id: f.site.id)
    assert {:ok, _} = CMS.Communities.set_tag(article, tag.id, f.owner, Ecto.UUID.generate())

    event =
      Repo.get_by!(Event,
        type: "subs_post_topic_tags",
        business_key: Jason.encode!([first.payload["publication_ref"], 2])
      )

    assert {:ok, %{claims: pending}} = claim(f.registry, event.id)
    assert pending[topic.condition_id] == :pending
    refute Repo.get_by(Match, condition_id: topic.condition_id)

    index(binding)
    assert {:ok, %{claims: claims}} = claim(f.registry, event.id)

    assert %Match{selection_ref: original, source_event_id: source} =
             match = claims[topic.condition_id]

    assert source == event.id
    assert is_binary(match.topic_evidence["body_hash"])

    {_next, edit} =
      edit_body(f, article, binding, original, mock_body_bag(mock_rich_text("Docker again")))

    assert {:ok, %{claims: delayed}} = claim(f.registry, edit.id)
    assert delayed[topic.condition_id] == :pending
    index(binding)
    assert {:ok, %{claims: ^claims}} = claim(f.registry, edit.id)

    assert {:ok, :eligible} =
             Repo.transact_result(fn -> Subs.TopicMatches.verify_delivery(match) end)

    assert {:ok, %{claims: ^claims}} = claim(f.registry, first.id)
  end

  test "私有成员标签与正文原版交集，撤权重入不能重领", f do
    private = %{action: :private, member_id: 0, user_id: 0, boundary: 0}

    assert {:ok, %{boundary: 1}} =
             CMS.update_private_membership(f.site, f.owner, Ecto.UUID.generate(), private)

    grant = %{private | action: :grant, user_id: f.actor.id, boundary: 1}

    assert {:ok, %{receipt: %{"member_id" => member}, boundary: 2}} =
             CMS.update_private_membership(f.site, f.owner, Ecto.UUID.generate(), grant)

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
      "text" => "Docker",
      "sources" => [
        %{
          "resource" => "artiment",
          "filter" => %{"field" => "tag", "op" => "eq", "value" => tag.slug}
        }
      ]
    }

    select = %{action: :select, subscription_id: 0, revision: 0, condition_id: 0, query: query}

    assert {:ok, %{current: [topic]}} =
             Subs.update_topic(f.site, f.actor, Ecto.UUID.generate(), select)

    only_tags = %{
      select
      | query: Map.delete(query, "text"),
        subscription_id: topic.subscription_id,
        revision: topic.revision
    }

    assert {:ok, %{current: [_, tags_only]}} =
             Subs.update_topic(f.site, f.actor, Ecto.UUID.generate(), only_tags)

    attrs =
      mock_attrs(:post, %{community_id: f.site.id, author: %{user: f.owner}, title: "Release"})

    attrs =
      attrs
      |> Map.delete(:body)
      |> Map.put(:body_bag, mock_body_bag(mock_rich_text("Docker ready")))

    assert {:ok, %{article: article}} =
             CMS.Articles.create_and_publish_article(f.site, :post, attrs, f.owner,
               command_id: Ecto.UUID.generate()
             )

    binding = Repo.get_by!(BindingInstance, article_id: article.id, community_id: f.site.id)
    assert %{state: :withdrawn} = index(binding)

    first =
      Repo.get_by!(Event,
        type: "subs_post_topic_selection",
        business_key: key(binding.id, article.id)
      )

    assert {:ok, %{claims: initial}} = claim(f.registry, first.id)
    assert initial[topic.condition_id] == :skip

    assert {:ok, _} = CMS.Communities.set_tag(article, tag.id, f.owner, Ecto.UUID.generate())

    event =
      Repo.get_by!(Event,
        type: "subs_post_topic_tags",
        business_key: Jason.encode!([first.payload["publication_ref"], 2])
      )

    assert {:ok, %{claims: claims}} = claim(f.registry, event.id)

    assert %Match{member_id: ^member, private_boundary: 2, source_event_id: id} =
             match = claims[topic.condition_id]

    assert %Match{member_id: ^member, private_boundary: 2} =
             direct = claims[tags_only.condition_id]

    assert direct.source_event_id == match.source_event_id
    assert id == event.id
    assert match.topic_evidence["source"] == "private_snapshot"
    assert is_binary(match.topic_evidence["body_hash"])
    assert {:ok, %{claims: ^claims}} = claim(f.registry, first.id)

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

    verify = fn ->
      assert {:ok, result} = read_tag_only(f.actor.id, anchor)

      result[match.match_ref]
    end

    assert %{eligibility: :eligible, access: :public} = verify.()
    lost_body = mock_body_bag(mock_rich_text("Another topic"))
    {lost, lost_event} = edit_body(f, article, binding, match.selection_ref, lost_body)
    assert {:ok, %{claims: lost_claims}} = claim(f.registry, lost_event.id)
    assert lost_claims[topic.condition_id] == :skip
    assert lost_claims[tags_only.condition_id].match_ref == direct.match_ref

    assert {:ok, :eligible} =
             Repo.transact_result(fn -> Subs.TopicMatches.verify_delivery(direct) end)

    assert %{eligibility: :suspended} = verify.()

    restored_body = mock_body_bag(mock_rich_text("Docker returns"))
    {restored, restored_event} = edit_body(f, article, binding, lost.snapshot_id, restored_body)
    assert {:ok, %{claims: restored_claims}} = claim(f.registry, restored_event.id)
    assert restored_claims[topic.condition_id] == :skip
    assert restored_claims[tags_only.condition_id].match_ref == direct.match_ref
    assert %{eligibility: :suspended} = verify.()
    assert {:ok, %{claims: ^restored_claims}} = claim(f.registry, event.id)

    revoke = %{grant | action: :revoke, member_id: member, boundary: 2}

    assert {:ok, %{boundary: 3}} =
             CMS.update_private_membership(f.site, f.owner, Ecto.UUID.generate(), revoke)

    assert {:ok, :terminated} =
             Repo.transact_result(fn -> Subs.TopicMatches.verify_delivery(match) end)

    assert %{eligibility: :terminated, access: :terminated} = verify.()

    assert {:ok, %{receipt: %{"member_id" => renewed}, boundary: 4}} =
             CMS.update_private_membership(f.site, f.owner, Ecto.UUID.generate(), %{
               grant
               | boundary: 3
             })

    refute renewed == member

    assert {:ok, %{current: [replacement]}} =
             Subs.update_topic(f.site, f.actor, Ecto.UUID.generate(), select)

    refute replacement.condition_id == topic.condition_id
    assert {:ok, %{claims: %{}}} = claim(f.registry, event.id)
    assert %{eligibility: :terminated, access: :terminated} = verify.()

    fresh_body = mock_body_bag(mock_rich_text("Docker after grant"))
    {fresh, new_event} = edit_body(f, article, binding, restored.snapshot_id, fresh_body)
    assert {:ok, %{claims: fresh_claims}} = claim(f.registry, new_event.id)

    assert %Match{member_id: ^renewed, private_boundary: 4, selection_ref: snapshot} =
             fresh_claims[replacement.condition_id]

    assert snapshot == fresh.snapshot_id
    assert %{eligibility: :terminated, access: :terminated} = verify.()
  end

  test "编辑首次全文命中等待原版索引，重放不重复认领", f do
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

    request = %{action: :select, subscription_id: 0, revision: 0, condition_id: 0, query: rule}

    assert {:ok, %{current: [topic]}} =
             Subs.update_topic(f.site, f.actor, Ecto.UUID.generate(), request)

    attrs =
      mock_attrs(:post, %{
        title: "initial version",
        community_id: f.site.id,
        author: %{user: f.owner}
      })

    assert {:ok, article} = create_published_article(f.site, :post, attrs, f.owner)
    binding = Repo.get_by!(BindingInstance, article_id: article.id, community_id: f.site.id)
    initial = index(binding)

    first =
      Repo.get_by!(Event,
        type: "subs_post_topic_selection",
        business_key: key(binding.id, article.id)
      )

    copy = Repo.get_by!(ArticleWorkingCopy, article_id: article.id, scope_type: :default)

    assert {:ok, saved} =
             CMS.Articles.save_working_copy(
               article,
               f.site,
               copy.id,
               %{title: "Docker release"},
               copy.revision,
               f.owner,
               Ecto.UUID.generate()
             )

    assert {:ok, _} =
             CMS.Gate.RateLimit.Publish.mock_publish_throttle_attr(:last_publish_time, f.owner,
               minutes: -60
             )

    assert {:ok, %{public: public}} =
             CMS.Articles.publish_article(
               article,
               f.site,
               %{working_copy_id: copy.id, revision: saved.revision},
               initial.snapshot_id,
               f.owner,
               Ecto.UUID.generate()
             )

    edit =
      Repo.get_by!(Event,
        type: "subs_post_topic_selection",
        business_key: key(binding.id, article.id, public.snapshot_id)
      )

    assert {:ok, %{claims: claims}} = claim(f.registry, edit.id)
    assert claims[topic.condition_id] == :pending
    refute Repo.get_by(Match, condition_id: topic.condition_id)
    index(binding)
    assert {:ok, %{claims: claims}} = claim(f.registry, edit.id)
    assert %Match{topic_revision: 2, occurrence_ref: origin} = match = claims[topic.condition_id]
    assert origin == edit.id
    assert match.selection_ref == public.snapshot_id
    assert {:ok, %{claims: replay}} = claim(f.registry, first.id)
    assert replay[topic.condition_id].match_ref == match.match_ref

    assert {:ok, :eligible} =
             Repo.transact_result(fn -> Subs.TopicMatches.verify_delivery(match) end)

    anchor = %{
      match_ref: match.match_ref,
      scope_ref: match.scope_ref,
      occurrence_type: :edit,
      occurrence_ref: match.operation_ref,
      actor_id: f.owner.id,
      occurred_at: match.occurred_at,
      generation: match.channel_generation
    }

    ref = match.match_ref

    assert {:ok, %{^ref => %{access: :public, eligibility: :eligible}}} =
             Repo.transact_result(fn ->
               Subs.verify_post_topic_reads_in_transaction(f.actor.id, [anchor])
             end)

    assert {:error, :topic_unverified} =
             Repo.transact_result(fn ->
               Subs.verify_post_topic_reads_in_transaction(f.actor.id, [
                 %{anchor | occurrence_ref: edit.id}
               ])
             end)

    request = %{
      action: :cancel,
      subscription_id: topic.subscription_id,
      condition_id: topic.condition_id,
      revision: topic.revision,
      query: nil
    }

    assert {:ok, _} = Subs.update_topic(f.site, f.actor, Ecto.UUID.generate(), request)

    assert {:ok, :terminated} =
             Repo.transact_result(fn -> Subs.TopicMatches.verify_delivery(match) end)
  end

  test "私有正文首次命中与编辑提及同次展示，撤权重入不能重领", f do
    %{
      member: member,
      grant: grant,
      match: match,
      id: id,
      topic: topic,
      select: select,
      article: article,
      binding: binding,
      public: public,
      edit: edit
    } = private_edit(f)

    revoke = %{grant | action: :revoke, member_id: member, boundary: 2}

    assert {:ok, %{boundary: 3}} =
             CMS.update_private_membership(f.site, f.owner, Ecto.UUID.generate(), revoke)

    assert {:ok, :terminated} =
             Repo.transact_result(fn -> Subs.TopicMatches.verify_delivery(match) end)

    recheck_scope(f, "member", member)

    assert {:ok, %{boundary: 4, receipt: %{"member_id" => renewed}}} =
             CMS.update_private_membership(f.site, f.owner, Ecto.UUID.generate(), %{
               grant
               | boundary: 3
             })

    refute member == renewed

    assert {:ok, %{current: [new_topic]}} =
             Subs.update_topic(f.site, f.actor, Ecto.UUID.generate(), select)

    refute new_topic.condition_id == topic.condition_id
    assert {:ok, %{claims: %{}}} = claim(f.registry, edit.id)

    assert {:ok, :terminated} =
             Repo.transact_result(fn -> Subs.TopicMatches.verify_delivery(match) end)

    assert {:error, _} = GroupherServer.Messaging.inbox_detail(f.actor.id, to_string(id))

    assert {:ok, %{entries: []}} =
             GroupherServer.Messaging.inbox_page(f.actor.id, :mention, 10, nil)

    next_body = mock_body_bag(mock_rich_text("Docker after rejoining"))
    {next, third} = edit_body(f, article, binding, public.snapshot_id, next_body)
    assert {:ok, %{claims: renewed_claims}} = claim(f.registry, third.id)

    assert %Match{member_id: ^renewed, private_boundary: 4, topic_revision: 3} =
             renewed_claims[new_topic.condition_id]

    assert renewed_claims[new_topic.condition_id].selection_ref == next.snapshot_id
    assert %{state: :withdrawn} = index(binding)
  end

  test "模块关闭与重开终止原选版资格", f do
    %{match: match} = private_edit(f)

    for enabled <- [false, true] do
      assert {:ok, _} =
               CMS.Dashboard.update_for_operations(
                 f.site,
                 :enable,
                 %{post: enabled},
                 Ecto.UUID.generate()
               )

      assert {:ok, :terminated} =
               Repo.transact_result(fn -> Subs.TopicMatches.verify_delivery(match) end)

      unless enabled, do: recheck_scope(f, "module", f.site.ref)
    end
  end

  test "换绑后原绑定重查撤销编辑话题", f do
    %{match: match, article: article, binding: binding} = private_edit(f)
    {:ok, destination} = mock_community(f.owner)

    assert {:ok, _} =
             CMS.move_article(f.site, destination, article.id, [], f.owner, Ecto.UUID.generate())

    assert %{close_operation_ref: operation} = Repo.get!(BindingInstance, binding.id)

    assert {:ok, :terminated} =
             Repo.transact_result(fn -> Subs.TopicMatches.verify_delivery(match) end)

    recheck_scope(f, "binding", operation)
  end

  test "私有编辑在恢复窗口按原选版合并且不重复", f do
    Application.put_env(:groupher_server, :post_subscription_recovery_seconds, 120)
    EventHub.install_registry!()
    %{article: article, match: match} = private_edit(f, :pending)

    assert {:ok, %{entries: []}} =
             GroupherServer.Messaging.inbox_page(f.actor.id, :mention, 10, nil)

    assert {:ok, item} = CMS.Articles.trash(article, f.owner, community: f.site)

    assert {:ok, _} =
             CMS.Articles.restore_trashed_receipt(item.hash_id, f.owner,
               command_id: Ecto.UUID.generate(),
               community_id: f.site.id,
               thread: :post
             )

    page = Repo.get_by!(Event, type: "subs_post_topic_restore_page", suboperation_ref: "first")
    run_recovery(f, page)

    delivery =
      Repo.get_by!(Event,
        type: "subs_post_topic_restore_match",
        suboperation_ref: match.match_ref
      )

    run_recovery(f, delivery)

    assert {:ok, %{entries: [%{id: id}]}} =
             GroupherServer.Messaging.inbox_page(f.actor.id, :mention, 10, nil)

    run_topic(f, delivery, :subs_post_topic_restore_match)

    assert {:ok, %{entries: [%{id: ^id}]}} =
             GroupherServer.Messaging.inbox_page(f.actor.id, :mention, 10, nil)

    assert {:ok, %{entries: []}} =
             GroupherServer.Messaging.inbox_page(f.actor.id, :notification, 10, nil)
  end

  defp read_tag_only(recipient, anchor) do
    # 回滚测试保存点，使后续标签命令保留原事务的写权限。
    assert {:error, {:checked, result}} =
             Repo.transaction(fn ->
               settings = from(m in Match, where: m.match_ref == ^anchor.match_ref)

               assert "on" =
                        Repo.one!(
                          from(m in settings,
                            select:
                              fragment("set_config(?, ?, true)", "transaction_read_only", "on")
                          )
                        )

               assert "on" =
                        Repo.one!(
                          from(m in settings,
                            select: fragment("current_setting(?)", "transaction_read_only")
                          )
                        )

               result = Subs.verify_post_topic_reads_in_transaction(recipient, [anchor])
               Repo.rollback({:checked, result})
             end)

    result
  end

  defp tag_fixture(f, tagged?, text \\ "") do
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
      "text" => text,
      "communities" => [f.site.ref],
      "sources" => [
        %{
          "resource" => "artiment",
          "filter" => %{"field" => "tag", "op" => "eq", "value" => tag.slug}
        }
      ]
    }

    request = %{action: :select, subscription_id: 0, revision: 0, condition_id: 0, query: query}

    assert {:ok, %{current: [topic]}} =
             Subs.update_topic(f.site, f.actor, Ecto.UUID.generate(), request)

    attrs =
      mock_attrs(:post, %{
        community_id: f.site.id,
        title: text <> " release",
        author: %{user: f.owner},
        community_tags: if(tagged?, do: [tag.id], else: [])
      })

    assert {:ok, article} = create_published_article(f.site, :post, attrs, f.owner)
    binding = Repo.get_by!(BindingInstance, article_id: article.id, community_id: f.site.id)

    first =
      Repo.get_by!(Event,
        type: "subs_post_topic_selection",
        business_key: key(binding.id, article.id)
      )

    {tag, topic, article, first}
  end

  defp private_edit(f, mode \\ :deliver) do
    initial = %{action: :private, member_id: 0, user_id: 0, boundary: 0}

    assert {:ok, %{boundary: 1}} =
             CMS.update_private_membership(f.site, f.owner, Ecto.UUID.generate(), initial)

    grant = %{initial | action: :grant, user_id: f.actor.id, boundary: 1}

    assert {:ok, %{receipt: %{"member_id" => member}, boundary: 2}} =
             CMS.update_private_membership(f.site, f.owner, Ecto.UUID.generate(), grant)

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

    first =
      Repo.get_by!(Event,
        type: "subs_post_topic_selection",
        business_key: key(binding.id, article.id)
      )

    assert {:ok, %{claims: before}} = claim(f.registry, first.id)
    assert before[topic.condition_id] == :skip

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

    {public, edit} = edit_body(f, article, binding, original.selection_ref, body)

    assert %{state: :withdrawn} = index(binding)
    assert {:ok, %{claims: claims}} = claim(f.registry, edit.id)

    assert %Match{topic_revision: 2, member_id: ^member, private_boundary: 2} =
             match =
             claims[topic.condition_id]

    assert match.topic_evidence["source"] == "private_snapshot"
    assert match.selection_ref == public.snapshot_id
    assert {:ok, %{claims: replay}} = claim(f.registry, first.id)
    assert replay[topic.condition_id].match_ref == match.match_ref

    assert {:ok, :eligible} =
             Repo.transact_result(fn -> Subs.TopicMatches.verify_delivery(match) end)

    id = if mode == :deliver, do: deliver_edit(f, match)

    %{
      member: member,
      grant: grant,
      match: match,
      id: id,
      topic: topic,
      select: select,
      article: article,
      binding: binding,
      public: public,
      edit: edit
    }
  end

  defp deliver_edit(f, match) do
    mention =
      Repo.get_by!(Event,
        type: "article_edit_mention_recorded",
        operation_ref: match.operation_ref
      )

    topic_event =
      Repo.get_by!(Event, type: "subs_post_topic_matched", suboperation_ref: match.match_ref)

    {:ok, direct_registry} = EventHub.live_registry(:direct_mentions)

    {:ok, original_mention} =
      EventHub.source_event(direct_registry, mention.id, :article_edit_mention_recorded, 1)

    assert {:ok, :completed} =
             Repo.transact_result(fn ->
               CMS.Articles.EditMention.handle(original_mention, %{item_key: "main"})
             end)

    assert {:ok, :mention} =
             Repo.transact_result(fn ->
               Subs.TopicInbox.reconcile_in_transaction(f.registry, topic_event.id)
             end)

    assert {:ok, %{entries: [%{id: id, read_ref: read_ref}]}} =
             GroupherServer.Messaging.inbox_page(f.actor.id, :mention, 10, nil)

    assert {:ok, %{entries: []}} =
             GroupherServer.Messaging.inbox_page(f.actor.id, :notification, 10, nil)

    assert {:ok, _} = GroupherServer.Messaging.inbox_detail(f.actor.id, to_string(id))

    assert {:ok, %{affected_count: 1}} =
             GroupherServer.Messaging.confirm_inbox(f.actor.id, read_ref)

    id
  end

  defp recheck_scope(f, type, ref) do
    scope = Repo.get_by!(Event, type: "subs_match_recheck_scope", suboperation_ref: type)
    assert scope.payload["scope_ref"] == ref
    run_topic(f, scope, :subs_match_recheck_scope)
    item = Repo.get_by!(Event, type: "subs_post_topic_recheck_item", causation_id: scope.id)
    run_topic(f, item, :subs_post_topic_recheck_item)
  end

  defp run_recovery(f, row) do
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

  defp run_topic(f, row, type) do
    assert {:ok, event} = EventHub.source_event(f.registry, row.id, type, 1)
    assert {:ok, :completed} = Repo.transact_result(fn -> Subs.TopicScan.handle(event, nil) end)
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
