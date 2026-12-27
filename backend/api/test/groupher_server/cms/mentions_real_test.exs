defmodule GroupherServer.Test.CMS.MentionsRealTest do
  @moduledoc "真实命令调用 MG1，校验选版、关系与回滚。"
  use GroupherServer.TestMate, async: false

  alias CMS.Model.{ArticlePublic, ArticleBinding, CommentBody, CommunityAdmin}
  alias CMS.Model.Mentions.{Endpoint, Relation}
  alias CMS.Mentions

  setup do
    {community, post, attrs, actor} = mock_article(:post)
    {:ok, bob} = db_insert(:user)

    mention = %{
      "type" => "mention",
      "key" => "user:#{bob.login}",
      "children" => [%{"text" => bob.login}]
    }

    bag = mock_body_bag(Jason.encode!([%{"type" => "p", "children" => [mention, mention]}]))
    attrs = attrs |> Map.delete(:body) |> Map.put(:body_bag, bag)
    {:ok, community: community, post: post, attrs: attrs, bag: bag, actor: actor, bob: bob}
  end

  test "文章创建并发布后立即可反查，命令重放不重写，回滚撤销选版与边", ctx do
    command_id = Ecto.UUID.generate()

    invoke = fn ->
      CMS.Articles.create_and_publish_article(ctx.community, :post, ctx.attrs, ctx.actor,
        command_id: command_id
      )
    end

    assert {:error, {:abort, id}} =
             Repo.transact_result(fn ->
               assert {:ok, %{article: source}} = invoke.()
               assert_article(ctx, source.id)
               {:error, {:abort, source.id}}
             end)

    refute Repo.get(ArticlePublic, id)
    refute Repo.get_by(Relation, source_article_id: id)
    assert {:ok, %{article: source}} = invoke.()
    row = assert_article(ctx, source.id)
    assert {:ok, _} = invoke.()
    assert ^row = Repo.get!(Relation, row.id)
  end

  test "创建、回复和编辑用命令返回的正文，删除再加换实例", ctx do
    binding =
      Repo.get_by!(ArticleBinding, article_id: ctx.post.id, community_id: ctx.community.id)

    {parent, create_count} =
      measure(fn ->
        {:ok, comment} =
          CMS.Comments.create_comment(
            ctx.community,
            :post,
            binding.inner_id,
            ctx.bag,
            ctx.actor,
            Ecto.UUID.generate()
          )

        comment
      end)

    {reply, reply_count} =
      measure(fn ->
        {:ok, comment} =
          CMS.Comments.reply_comment(parent, ctx.bag, ctx.actor, Ecto.UUID.generate())

        comment
      end)

    assert {_, 1, _} = create_count
    assert {_, 1, _} = reply_count
    IO.inspect({create_count, reply_count}, label: "F5 create and reply")

    assert {:ok, %{entries: rows}} =
             Mentions.mentioned_by(ctx.community.slug, {:user, ctx.bob.id})

    assert length(rows) == 2
    assert Enum.all?(rows, &(&1.occurrences_count == 2))
    old = Repo.get_by!(Relation, source_comment_id: reply.id)

    assert {:error, :abort} =
             Repo.transact_result(fn ->
               assert {:ok, _} =
                        CMS.Comments.update_comment(
                          reply,
                          mock_comment("removed references"),
                          1,
                          ctx.actor,
                          Ecto.UUID.generate()
                        )

               refute Repo.get(Relation, old.id)
               {:error, :abort}
             end)

    assert Repo.get_by!(CommentBody, comment_id: reply.id).version == 1
    assert Repo.get!(Relation, old.id).id == old.id

    assert {:ok, _} =
             CMS.Comments.update_comment(
               reply,
               mock_comment("removed references"),
               1,
               ctx.actor,
               Ecto.UUID.generate()
             )

    refute Repo.get(Relation, old.id)

    {{:ok, _}, edit_count} =
      measure(fn ->
        CMS.Comments.update_comment(reply, ctx.bag, 2, ctx.actor, Ecto.UUID.generate())
      end)

    assert {_, 1, _} = edit_count
    IO.inspect(edit_count, label: "F5 edit")

    new = Repo.get_by!(Relation, source_comment_id: reply.id)
    refute old.id == new.id
    assert new.comment_version == 3
    assert {:ok, _} = CMS.Comments.delete_comment(reply, ctx.actor, Ecto.UUID.generate())
    refute Repo.get(Relation, new.id)
    refute Repo.get_by(Endpoint, type: :comment, comment_id: reply.id)
  end

  test "解绑原绑定撤销原评论出边", ctx do
    assert {:ok, other} = mock_community(ctx.actor)

    assert {:ok, _} =
             CMS.Articles.mirror(
               other,
               ctx.post.id,
               [],
               ctx.actor,
               ctx.community,
               Ecto.UUID.generate()
             )

    binding =
      Repo.get_by!(ArticleBinding, article_id: ctx.post.id, community_id: ctx.community.id)

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               ctx.community,
               :post,
               binding.inner_id,
               ctx.bag,
               ctx.actor,
               Ecto.UUID.generate()
             )

    assert Repo.get_by!(Relation, source_comment_id: comment.id).source_binding_ref

    assert {:ok, :done} =
             CMS.Articles.unmirror(ctx.community, ctx.post.id, ctx.actor, Ecto.UUID.generate())

    refute Repo.get_by(Relation, source_comment_id: comment.id)
  end

  test "Doc 队列发布选定快照，编辑回滚保留公开头和原关系", ctx do
    {_, doc, _, _} = mock_article(:doc, ctx.community, ctx.actor)

    update = fn bag ->
      CMS.Seeds.Docs.update(
        ctx.community,
        doc.id,
        %{title: "Doc with references", body_bag: bag},
        ctx.actor,
        Ecto.UUID.generate()
      )
    end

    assert {:ok, _} = update.(ctx.bag)
    row = assert_article(ctx, doc.id)

    assert {:error, :abort} =
             Repo.transact_result(fn ->
               assert {:ok, _} = update.(mock_body_bag(mock_rich_text("clean doc")))
               refute Repo.get(Relation, row.id)
               {:error, :abort}
             end)

    assert Repo.get!(ArticlePublic, doc.id).snapshot_id == row.snapshot_id
    assert Repo.get!(Relation, row.id).id == row.id
  end

  test "Ticket 选择原快照，发布失败时草稿和引用共同回退", ctx do
    grants =
      Map.new(
        ~w(ticket.create ticket.link_source ticket.read_internal ticket.update ticket.transition ticket.assign ticket.manage_case ticket.manage_visibility),
        &{&1, true}
      )

    member =
      Repo.get_by(CommunityAdmin, user_id: ctx.actor.id, community_id: ctx.community.id) ||
        %CommunityAdmin{}

    member
    |> CommunityAdmin.changeset(%{
      user_id: ctx.actor.id,
      community_id: ctx.community.id,
      permissions: Map.merge(member.permissions || %{}, grants)
    })
    |> Repo.insert_or_update!()

    assert {:ok, %{article: post}} =
             CMS.Articles.create_and_publish_article(ctx.community, :post, ctx.attrs, ctx.actor,
               command_id: Ecto.UUID.generate()
             )

    assert {:ok, ticket} =
             CMS.Tickets.create_from_post(
               ctx.community,
               post.id,
               %{title: "Referenced ticket", digest: "Draft summary"},
               ctx.actor,
               Ecto.UUID.generate()
             )

    assert {:ok, draft} = CMS.Tickets.internal_ticket(ctx.community, ticket.id, ctx.actor)

    run = fn ->
      CMS.Tickets.publish(
        ctx.community,
        ticket.id,
        "Approved",
        draft.working_copy_revision,
        draft.lifecycle_version,
        draft.workflow_version,
        ctx.actor,
        Ecto.UUID.generate(),
        CMS.Tickets.Publication.preview_anchor(ctx.community, ticket.id)
      )
    end

    assert {:error, :abort} =
             Repo.transact_result(fn ->
               assert {:ok, _} = run.()
               assert_article(ctx, ticket.id)
               {:error, :abort}
             end)

    refute Repo.get(ArticlePublic, ticket.id)
    refute Repo.get_by(Relation, source_article_id: ticket.id)
    assert {:ok, _} = run.()
    assert_article(ctx, ticket.id)
    refute Repo.get_by(CMS.Model.Mentions.Receipt, source_ref: ticket.id)
  end

  defp measure(fun) do
    ref = make_ref()
    caller = self()
    decode = [:groupher_server, :front_desk, :project, :decode]
    sql = Repo.config()[:telemetry_prefix] ++ [:query]

    :ok =
      :telemetry.attach_many(
        ref,
        [decode, sql],
        fn event, _, _, _ ->
          if self() == caller, do: send(caller, {ref, event})
        end,
        nil
      )

    try do
      {elapsed, value} = :timer.tc(fun)
      {queries, decodes} = counts(ref, decode, 0, 0)
      {value, {queries, decodes, elapsed}}
    after
      :telemetry.detach(ref)
    end
  end

  defp counts(ref, decode, queries, decodes) do
    receive do
      {^ref, ^decode} -> counts(ref, decode, queries, decodes + 1)
      {^ref, _} -> counts(ref, decode, queries + 1, decodes)
    after
      0 -> {queries, decodes}
    end
  end

  defp assert_article(ctx, id) do
    row = Repo.get_by!(Relation, source_article_id: id)
    assert row.snapshot_id == Repo.get!(ArticlePublic, id).snapshot_id
    assert row.occurrences_count == 2
    assert row.target_user_id == ctx.bob.id
    refute Repo.get_by(Endpoint, article_id: id)

    assert {:ok, %{entries: edges}} =
             Mentions.mentioned_by(ctx.community.slug, {:user, ctx.bob.id})

    assert Enum.any?(edges, &(&1.id == row.id))
    row
  end
end
