defmodule GroupherServer.Test.CMS.Tickets.InteractionEventsTest do
  use GroupherServer.TestMate
  import Ecto.Query

  alias CMS.Model.CommentLifecycle
  alias CMS.Tickets.InteractionSources
  alias CMS.Tickets.Model.{InteractionIntent, FeedbackPath}

  setup do
    {community, article, _, owner} = mock_article(:blog)
    {:ok, guest} = db_insert(:user)

    {:ok, root} =
      CMS.Comments.create_comment(:blog, article, mock_comment("root"), owner, uuid())

    {:ok, branch} = CMS.Comments.reply_comment(root, mock_comment("branch"), guest, uuid())
    {:ok, sibling} = CMS.Comments.reply_comment(root, mock_comment("sibling"), owner, uuid())
    ticket_id = uuid()

    sources = [
      {:blog, article.id},
      {:comment, root.id},
      {:comment, branch.id},
      {:comment, sibling.id}
    ]

    keys =
      Map.new(sources, fn {type, id} = source ->
        {:ok, key} = InteractionSources.register(type, id)

        Repo.insert!(%FeedbackPath{
          community_id: community.id,
          post_id: key,
          ticket_id: ticket_id
        })

        {source, key}
      end)

    %{
      community: community,
      article: article,
      branch: branch,
      keys: keys,
      owner: owner,
      guest: guest
    }
  end

  test "direct comment reactions enqueue only that comment, including withdrawal and command replay",
       ctx do
    key = ctx.keys[{:comment, ctx.branch.id}]
    change = uuid()
    assert {:ok, _} = CMS.Interactions.upvote(ctx.branch, ctx.owner, change)
    refute Repo.exists?(from(i in InteractionIntent, where: i.post_id == ^key))
    dispatch_ticket!()
    receipt = Repo.get_by!(CMS.Model.CommandReceipt, command_id: change)

    assert Repo.get_by!(InteractionIntent, post_id: key, user_id: ctx.owner.id).operation_ref ==
             receipt.operation_ref

    assert {:ok, _} = CMS.Interactions.upvote(ctx.branch, ctx.owner, change)
    dispatch_ticket!()
    assert {:ok, _} = CMS.Interactions.undo_upvote(ctx.branch, ctx.owner, uuid())
    dispatch_ticket!()
    assert {:ok, _} = CMS.Interactions.emotion(ctx.branch, :beer, ctx.guest, uuid())
    dispatch_ticket!()
    assert {:ok, _} = CMS.Interactions.undo_emotion(ctx.branch, :beer, ctx.guest, uuid())
    dispatch_ticket!()
    assert {:ok, _} = CMS.Interactions.upvote(ctx.article, ctx.owner, uuid())
    dispatch_ticket!()

    assert events(ctx) == [
             {key, ctx.owner.id},
             {key, ctx.owner.id},
             {key, ctx.guest.id},
             {key, ctx.guest.id},
             {ctx.article.id, ctx.owner.id}
           ]
  end

  test "a first reply updates the article and only the directly replied comment", ctx do
    {:ok, new_user} = db_insert(:user)

    assert {:ok, _} =
             CMS.Comments.reply_comment(ctx.branch, mock_comment("first reply"), new_user, uuid())

    parent = ctx.keys[{:comment, ctx.branch.id}]

    assert Enum.sort(events(ctx)) ==
             Enum.sort([{ctx.article.id, new_user.id}, {parent, new_user.id}])
  end

  test "a second reply by the same person still changes the direct parent; hiding that reply also invalidates its own source",
       ctx do
    assert {:ok, reply} =
             CMS.Comments.reply_comment(ctx.branch, mock_comment("leaf"), ctx.guest, uuid())

    parent_key = ctx.keys[{:comment, ctx.branch.id}]
    assert events(ctx) == [{parent_key, ctx.guest.id}]

    {:ok, leaf_key} = InteractionSources.register(:comment, reply.id)

    Repo.insert!(%FeedbackPath{
      community_id: ctx.community.id,
      post_id: leaf_key,
      ticket_id: uuid()
    })

    lifecycle = Repo.get_by!(CommentLifecycle, comment_id: reply.id)

    assert {:ok, _} =
             Repo.transact_result(fn ->
               CMS.Comments.Lifecycle.apply_review_block(lifecycle, %{
                 operation_ref: uuid(),
                 scope_key: "platform",
                 type: :manual_hold,
                 source_ref: "interaction-events-#{reply.id}",
                 source: :human,
                 applied_at: DateTime.utc_now(:second)
               })
             end)

    assert Enum.sort(Enum.drop(events(ctx), 1)) ==
             Enum.sort([{parent_key, ctx.guest.id}, {leaf_key, nil}])
  end

  defp dispatch_ticket! do
    assert {:ok, _} = CMS.Outbox.InteractionDispatcher.dispatch()
    assert {:ok, _} = CMS.Interactions.Consumers.run(:ticket)
  end

  defp events(%{community: c}) do
    Repo.all(
      from(ch in InteractionIntent,
        where: ch.community_id == ^c.id,
        order_by: ch.id,
        select: {ch.post_id, ch.user_id}
      )
    )
  end

  defp uuid, do: Ecto.UUID.generate()
end
