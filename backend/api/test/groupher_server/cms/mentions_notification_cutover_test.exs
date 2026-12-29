defmodule GroupherServer.Test.CMS.MentionsNotificationCutoverTest do
  @moduledoc "真实评论命令、投影和原邮箱消费的通知切换验收。"
  use GroupherServer.TestMate, async: false
  alias CMS.Model.{ArticleBinding, Mentions.Relation}
  alias CMS.Outbox.Event
  alias GroupherServer.{EventHub, Jobs, Messaging}
  alias Jobs.CMSMentionNotifier
  alias Messaging.Model.Mention

  setup tags do
    if tags[:live_direct_mentions] do
      key = :event_hub_live_scopes
      previous = Application.get_env(:groupher_server, key, [])
      Application.put_env(:groupher_server, key, Enum.uniq([:direct_mentions | previous]))
      EventHub.install_registry!()

      on_exit(fn ->
        Application.put_env(:groupher_server, key, previous)
        EventHub.install_registry!()
      end)
    end

    {community, post, _, actor} = mock_article(:post)
    {:ok, bob} = db_insert(:user)

    if tags[:live_direct_mentions] || tags[:default_notice] do
      assert {:ok, _} =
               Messaging.update_direct_preferences(bob, Ecto.UUID.generate(), %{
                 enabled: true,
                 generation: 0
               })
    end

    binding = Repo.get_by!(ArticleBinding, article_id: post.id, community_id: community.id)

    mention = %{
      "type" => "mention",
      "key" => "user:#{bob.login}",
      "children" => [%{"text" => bob.login}]
    }

    bag = mock_body_bag(Jason.encode!([%{"type" => "p", "children" => [mention, mention]}]))

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        binding.inner_id,
        bag,
        actor,
        Ecto.UUID.generate()
      )

    event = Repo.get_by!(Event, event: "comment.post_created", resource_id: post.id)
    {:ok, comment: comment, actor: actor, bob: bob, bag: bag, event: event, community: community}
  end

  @tag :live_direct_mentions
  test "一级评论延迟投影，重复领取只在本人统一邮箱显示一次", ctx do
    assert notifications(ctx.comment) == []
    assert {:ok, :applied} = CMS.Comments.PostCreated.project(ctx.event)
    assert {:ok, :already_applied} = CMS.Comments.PostCreated.project(ctx.event)
    assert notifications(ctx.comment) == []

    origins =
      Repo.all(
        from(e in EventHub.Model.Event,
          where:
            e.type == "post_comment_noticed" and
              fragment("?->>'comment_id' = ?", e.payload, ^Integer.to_string(ctx.comment.id))
        )
      )

    assert [origin] = origins
    assert origin.payload["recipient_id"] == ctx.bob.id
    assert origin.payload["generation"] == 1
    assert {:ok, registry} = EventHub.live_registry(:direct_mentions)
    assert {:ok, _} = EventHub.handoff(registry, origin.id, %{})
    assert {:ok, [%{status: :completed}]} = EventHub.consume(registry, :post_comment_notice, 0, 1)
    assert {:ok, _} = EventHub.handoff(registry, origin.id, %{})
    assert {:ok, []} = EventHub.consume(registry, :post_comment_notice, 0, 1)

    assert {:ok, %{entries: [%{read_ref: _}]}} =
             Messaging.inbox_page(ctx.bob.id, :mention, 10, nil)

    assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.actor.id, :mention, 10, nil)
    assert count(ctx) == 0
  end

  @tag :default_notice
  test "未投影时编辑沿用原 R，迟到交付只在本人邮箱出现一次", ctx do
    assert {:error, :event_hub_disabled} = EventHub.live_registry(:direct_mentions)
    origin = original(ctx.comment)
    edge = Repo.get_by!(Relation, source_comment_id: ctx.comment.id)

    assert {:ok, edited} =
             CMS.Comments.update_comment(ctx.comment, ctx.bag, 1, ctx.actor, Ecto.UUID.generate())

    assert original(ctx.comment).id == origin.id
    assert Repo.get!(Relation, edge.id).comment_version == 2
    assert {:ok, :applied} = CMS.Comments.PostCreated.project(ctx.event)
    assert notifications(ctx.comment) == []
    assert {:ok, :pass} = deliver(handoff(origin))
    assert {:ok, %{entries: [%{id: id}]}} = Messaging.inbox_page(ctx.bob.id, :mention, 10, nil)

    assert {:ok, _} =
             CMS.Comments.update_comment(
               edited.comment,
               ctx.bag,
               2,
               ctx.actor,
               Ecto.UUID.generate()
             )

    assert original(ctx.comment).id == origin.id
    assert {:ok, :pass} = deliver(handoff(origin))
    assert {:ok, %{entries: [%{id: ^id}]}} = Messaging.inbox_page(ctx.bob.id, :mention, 10, nil)
  end

  @tag :default_notice
  test "删除引用后迟到原发生不能交付", ctx do
    origin = original(ctx.comment)
    assert {:ok, :applied} = CMS.Comments.PostCreated.project(ctx.event)

    assert {:ok, _} =
             CMS.Comments.update_comment(
               ctx.comment,
               mock_comment("removed"),
               1,
               ctx.actor,
               Ecto.UUID.generate()
             )

    recheck =
      Repo.get_by!(EventHub.Model.Event,
        type: "post_comment_notice_rechecked",
        causation_id: origin.id
      )

    assert {:ok, :pass} = deliver(handoff(recheck))
    assert {:ok, :pass} = deliver(handoff(origin))
    assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.bob.id, :mention, 10, nil)
    assert count(ctx) == 0
  end

  @tag :default_notice
  test "来源撤权时暂缓，恢复后只发送一次", ctx do
    origin = original(ctx.comment)
    event = handoff(origin)

    article = Repo.get!(CMS.Model.Article, ctx.comment.article_id)
    assert {:ok, item} = CMS.Articles.trash(article, ctx.actor, community: ctx.community)
    assert {:snooze, 3600} = deliver(event)
    assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.bob.id, :mention, 10, nil)

    assert {:ok, _} =
             CMS.Articles.restore_trashed_receipt(item.hash_id, ctx.actor,
               command_id: Ecto.UUID.generate(),
               community_id: ctx.community.id,
               thread: :post
             )

    Repo.update_all(from(e in Event, where: e.id == ^event.id),
      set: [available_at: DateTime.utc_now(:second)]
    )

    assert {:ok, :pass} = deliver(event)
    assert {:ok, :pass} = deliver(event)

    assert {:ok, %{entries: [%{read_ref: _}]}} =
             Messaging.inbox_page(ctx.bob.id, :mention, 10, nil)

    assert count(ctx) == 0
  end

  defp original(comment) do
    Repo.one!(
      from(e in EventHub.Model.Event,
        where:
          e.type == "post_comment_noticed" and
            fragment("?->>'comment_id' = ?", e.payload, ^Integer.to_string(comment.id))
      )
    )
  end

  defp handoff(origin) do
    Repo.get_by!(Event, event: "comment.inbox_delivery", resource_id: origin.id)
  end

  test "旧载荷隔离保留原状态，既不写旧邮箱也不冒充已确认的新事实", ctx do
    assert {:ok, :applied} = CMS.Comments.PostCreated.project(ctx.event)
    origin = original(ctx.comment)
    # 现行写入总会冻结渠道，显式还原切换前没有渠道证明的原事实。
    assert origin.payload["generation"] == 1
    payload = Map.drop(origin.payload, ~w(generation enabled preference_ref))
    origin = origin |> Ecto.Changeset.change(payload: payload) |> Repo.update!()
    refute Map.has_key?(origin.payload, "generation")

    edge = Repo.get_by!(Relation, source_comment_id: ctx.comment.id)

    assert {:ok, event} =
             Repo.transact_result(fn ->
               CMS.Mentions.Effects.enqueue(
                 %{
                   "source_type" => "comment",
                   "source_ref" => ctx.comment.id,
                   "binding_id" => ctx.event.data["binding_id"],
                   "community_id" => ctx.event.data["community_id"],
                   "binding_ref" => origin.payload["scope_ref"],
                   "selection_ref" => 1,
                   "body_hash" => origin.payload["body_hash"],
                   "instance_ids" => [edge.id]
                 },
                 Ecto.UUID.generate()
               )
             end)

    initial = Repo.get!(Event, event.id)

    assert {:cancel, :mention_origin_unverified} = deliver(event)
    assert {:cancel, :mention_origin_unverified} = deliver(event)
    assert Repo.get!(Event, event.id) == initial
    assert count(ctx) == 0
    assert {:error, _} = deliver(handoff(origin))

    assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.bob.id, :mention, 10, nil)
  end

  defp notifications(comment) do
    Repo.all(
      from(e in Event,
        where: e.event == "mention.notify" and e.resource_id == ^"comment:#{comment.id}"
      )
    )
  end

  defp count(ctx) do
    Repo.aggregate(
      from(m in Mention, where: m.to_user_id == ^ctx.bob.id and m.comment_id == ^ctx.comment.id),
      :count
    )
  end

  defp deliver(event) do
    CMSMentionNotifier.perform(%Oban.Job{
      args: %{"event_id" => event.id},
      attempt: 1,
      max_attempts: 5
    })
  end
end
