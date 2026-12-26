defmodule GroupherServer.Test.CMS.MentionsNotificationCutoverTest do
  @moduledoc "真实评论命令、投影和原邮箱消费的通知切换验收。"
  use GroupherServer.TestMate, async: false
  alias CMS.Model.{ArticleBinding, Mentions.Relation}
  alias CMS.Outbox.Event
  alias GroupherServer.{Jobs, Messaging}
  alias Jobs.CMSMentionNotifier
  alias Messaging.Model.Mention

  setup do
    {community, post, _, actor} = mock_article(:post)
    {:ok, bob} = db_insert(:user)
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
    {:ok, comment: comment, actor: actor, bob: bob, bag: bag, event: event}
  end

  test "一级评论延迟投影，重复消费只入一次邮箱", ctx do
    assert notifications(ctx.comment) == []
    assert {:ok, :applied} = CMS.Comments.PostCreated.project(ctx.event)
    assert {:ok, :already_applied} = CMS.Comments.PostCreated.project(ctx.event)
    assert [event] = notifications(ctx.comment)
    assert {:ok, :pass} = deliver(event)
    assert {:ok, :pass} = deliver(event)
    assert count(ctx) == 1
  end

  test "未投影时编辑保留同一实例，迟到旧版本不发送，已消费后继续编辑不重复", ctx do
    relation = Repo.get_by!(Relation, source_comment_id: ctx.comment.id)

    assert {:ok, edited} =
             CMS.Comments.update_comment(ctx.comment, ctx.bag, 1, ctx.actor, Ecto.UUID.generate())

    assert [current] = notifications(ctx.comment)
    assert current.data["instance_ids"] == [relation.id]
    assert {:ok, :applied} = CMS.Comments.PostCreated.project(ctx.event)
    assert [old] = Enum.reject(notifications(ctx.comment), &(&1.id == current.id))
    assert {:ok, :pass} = deliver(old)
    assert count(ctx) == 0
    assert {:ok, :pass} = deliver(current)
    assert count(ctx) == 1

    assert {:ok, _} =
             CMS.Comments.update_comment(
               edited.comment,
               ctx.bag,
               2,
               ctx.actor,
               Ecto.UUID.generate()
             )

    assert length(notifications(ctx.comment)) == 2
  end

  test "删除引用后旧事件不再发送", ctx do
    assert {:ok, :applied} = CMS.Comments.PostCreated.project(ctx.event)
    assert [event] = notifications(ctx.comment)

    assert {:ok, _} =
             CMS.Comments.update_comment(
               ctx.comment,
               mock_comment("removed"),
               1,
               ctx.actor,
               Ecto.UUID.generate()
             )

    assert {:ok, :pass} = deliver(event)
    assert count(ctx) == 0
  end

  test "来源撤权时暂缓，恢复后只发送一次", ctx do
    assert {:ok, :applied} = CMS.Comments.PostCreated.project(ctx.event)
    assert [event] = notifications(ctx.comment)

    lifecycle =
      from(state in CMS.Model.CommentLifecycle, where: state.comment_id == ^ctx.comment.id)

    original = Repo.one!(lifecycle).state
    Repo.update_all(lifecycle, set: [state: :deleted])
    assert {:snooze, 3600} = deliver(event)
    assert count(ctx) == 0
    Repo.update_all(lifecycle, set: [state: original])
    assert {:ok, :pass} = deliver(event)
    assert count(ctx) == 1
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
