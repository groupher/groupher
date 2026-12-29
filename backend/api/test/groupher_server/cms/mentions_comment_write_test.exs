defmodule GroupherServer.Test.CMS.MentionsCommentWriteTest do
  use GroupherServer.TestMate, async: false

  alias CMS.Comments.Persist
  alias CMS.Mentions
  alias CMS.Model.CommentBody

  setup do
    {community, post, _, author} = mock_article(:post)
    binding = Repo.get_by!(ArticleBinding, article_id: post.id, community_id: community.id)
    {:ok, community: community, author: author, binding: binding}
  end

  test "创建与回复的写入返回体可直接投影，正文内容与持久行一致", ctx do
    {:ok, other} = db_insert(:user)
    body = mention_body(other)

    # 公开结果只回读展示所需的字段，观察命令事务内传给 Mentions 的原始正文。
    caller = self()
    tracer = spawn_link(fn -> forward_calls(caller) end)
    session = :trace.session_create(:mentions_comment_write, tracer, [])

    on_exit(fn ->
      :trace.session_destroy(session)
      send(tracer, :stop)
    end)

    Code.ensure_loaded!(CMS.Comments.Mentions)
    assert 1 == :trace.function(session, {CMS.Comments.Mentions, :created, 4}, true, [])
    :trace.process(session, self(), true, [:call])

    assert {:ok, created} =
             CMS.Comments.create_comment(
               ctx.community,
               :post,
               ctx.binding.inner_id,
               body,
               ctx.author,
               Ecto.UUID.generate()
             )

    assert {:ok, replied} =
             CMS.Comments.reply_comment(created, body, other, Ecto.UUID.generate())

    assert_receive {:written, parent}, 1000
    assert_receive {:written, reply}, 1000

    assert parent.id == created.id
    assert reply.id == replied.id
    assert reply.root_comment_id == parent.id
    assert_projection(parent, ctx.binding, 1)
    assert_projection(reply, ctx.binding, 1)
  end

  test "编辑的写入和命令回读均提供完整正文，局部选列不能借用标记", ctx do
    assert {:ok, comment} =
             CMS.Comments.create_comment(
               ctx.community,
               :post,
               ctx.binding.inner_id,
               mock_comment("original comment"),
               ctx.author,
               Ecto.UUID.generate()
             )

    assert {:ok, updated} =
             Repo.transact_result(fn ->
               Persist.update_content(comment, mention_body(ctx.author), 1)
             end)

    assert_projection(updated, ctx.binding, 2)

    assert {:ok, %{comment: edited}} =
             CMS.Comments.update_comment(
               comment,
               mention_body(ctx.author),
               2,
               ctx.author,
               Ecto.UUID.generate()
             )

    assert_projection(edited, ctx.binding, 3)

    partial =
      Repo.one!(
        from(body in CommentBody,
          where: body.comment_id == ^comment.id,
          select: struct(body, [:comment_id, :json, :body_hash, :updated_at])
        )
      )

    assert partial.version == 1
    assert is_nil(partial.project_selection)

    assert {:error, %{details: %{field: :version, reason: :unavailable}}} =
             Mentions.project_comment(
               %{edited | body: partial},
               %{binding: ctx.binding, instance_id: 101},
               Ecto.UUID.generate()
             )
  end

  defp forward_calls(caller) do
    receive do
      {:trace, ^caller, :call, {CMS.Comments.Mentions, :created, [comment | _]}} ->
        send(caller, {:written, comment})
        forward_calls(caller)

      :stop ->
        :ok
    end
  end

  defp mention_body(user) do
    node = %{
      "type" => "mention",
      "key" => "user:#{user.login}",
      "children" => [%{"text" => user.login}]
    }

    mock_body_bag(Jason.encode!([node]))
  end

  defp assert_projection(comment, binding, version) do
    stored = Repo.get_by!(CommentBody, comment_id: comment.id)

    assert {:ok, %{revision: revision, written_references: [node]}} =
             Mentions.project_comment(
               comment,
               %{binding: binding, instance_id: 101},
               Ecto.UUID.generate()
             )

    assert revision == %{version: version, body_hash: stored.body_hash}
    assert node.type == :user
    assert comment.body.project_selection == :full

    assert {:ok, %{version: ^version, body_hash: hash, plain_text: text}} =
             CMS.FrontDesk.project(comment.body, [:version, :body_hash, :plain_text])

    assert {hash, text} == {stored.body_hash, stored.plain_text}
  end
end
