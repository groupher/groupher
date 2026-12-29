defmodule GroupherServer.Test.CMS.MentionsMG1ProjectionTest do
  use ExUnit.Case, async: true

  alias GroupherServer.CMS
  alias CMS.Mentions

  alias CMS.Model.{
    ArticleBinding,
    ArticleBody,
    ArticlePublic,
    ArticleSnapshot,
    Comment,
    CommentBody
  }

  @article "00000000-0000-4000-8000-000000000001"
  @snapshot "00000000-0000-4000-8000-000000000002"
  @body "00000000-0000-4000-8000-000000000003"
  @operation "00000000-0000-4000-8000-000000000004"
  @time ~U[2026-12-26 10:00:00Z]
  @json ~S([{"type":"p","id":"p1","children":[{"type":"mention","key":"user:bob"},{"type":"a","url":"/u/bob"},{"type":"mention","key":"user:bob"}]}])
  @binding %ArticleBinding{id: 17, community_id: 9, article_id: @article, thread: :post}
  @scope %{binding: @binding, instance_id: 101}
  @key_scope %{binding_id: 17, community_id: 9, instance_id: 101}
  @public %ArticlePublic{
    article_id: @article,
    snapshot_id: @snapshot,
    published_at: @time,
    updated_at: @time
  }
  @selected %ArticleSnapshot{
    id: @snapshot,
    article_id: @article,
    body_id: @body,
    body: %ArticleBody{id: @body, article_id: @article, type: :snapshot, json: @json}
  }
  @comment %Comment{
    id: 123,
    thread: :post,
    article_id: @article,
    body: %CommentBody{
      comment_id: 123,
      version: 2,
      body_hash: "hash-v2",
      json: @json,
      updated_at: @time,
      project_selection: :full
    }
  }

  setup do
    event = [:groupher_server, :front_desk, :project, :decode]
    id = make_ref()
    :telemetry.attach(id, event, &__MODULE__.record/4, {self(), id})
    on_exit(fn -> :telemetry.detach(id) end)
    {:ok, trace: id}
  end

  def record(_event, _measurements, _metadata, {pid, id}) do
    if self() == pid, do: send(pid, {:decoded, id})
  end

  test "四类文章和 Ticket 都保留原绑定、选版及有序位置，每次仅解码一次", %{trace: id} do
    for thread <- [:post, :blog, :changelog, :doc, :ticket] do
      binding = %{@scope | binding: %{@binding | thread: thread}}

      assert {:ok,
              %{
                source: %{type: ^thread, article_id: @article},
                selection_key: {^thread, @article, @key_scope, @snapshot},
                revision: %{snapshot_id: @snapshot, published_at: @time},
                binding_id: 17,
                community_id: 9,
                operation_ref: @operation,
                written_references: written
              }} = Mentions.project_article(@public, @selected, binding, @operation)

      assert Enum.map(written, & &1.occurrence.path) == [[0, 0], [0, 1], [0, 2]]
      assert_received {:decoded, ^id}
      refute_received {:decoded, ^id}
    end
  end

  test "Doc 提及使用原发布时刻，不受公开行跨秒更新影响" do
    public = %{@public | updated_at: DateTime.add(@time, 1, :second)}
    doc = %{@scope | binding: %{@binding | thread: :doc}}

    assert {:ok, %{mentioned_at: @time}} =
             Mentions.project_article(public, @selected, doc, @operation)

    assert {:ok, %{mentioned_at: updated_at}} =
             Mentions.project_article(public, @selected, @scope, @operation)

    assert updated_at == public.updated_at
  end

  test "选版、正文所有者或绑定不一致时拒绝，且不解码", %{trace: id} do
    wrong_public = %{@public | snapshot_id: @body}
    wrong_body = %{@selected | body: %{@selected.body | type: :working_copy}}
    wrong_binding = %{@scope | binding: %{@binding | article_id: @snapshot}}

    for {public, snapshot, binding} <- [
          {wrong_public, @selected, @scope},
          {@public, wrong_body, @scope},
          {@public, @selected, wrong_binding}
        ] do
      assert {:error, :invalid_mention_selection} =
               Mentions.project_article(public, snapshot, binding, @operation)
    end

    refute_received {:decoded, ^id}
  end

  test "评论使用命令返回的版本和 hash，拒绝局部选列及父级不符", %{trace: id} do
    assert {:ok,
            %{
              source: %{type: :comment, comment_id: 123, parent: %{article_id: @article}},
              selection_key: {:comment, 123, @key_scope, 2},
              revision: %{version: 2, body_hash: "hash-v2"},
              binding_id: 17,
              written_references: [_, _, _]
            }} = Mentions.project_comment(@comment, @scope, @operation)

    assert_received {:decoded, ^id}
    partial = %{@comment | body: %{@comment.body | project_selection: [:json, :version]}}
    assert {:error, _} = Mentions.project_comment(partial, @scope, @operation)

    assert {:error, :invalid_mention_selection} =
             Mentions.project_comment(
               @comment,
               %{@scope | binding: %{@binding | thread: :doc}},
               @operation
             )

    refute_received {:decoded, ^id}
  end

  test "合法空正文与解析失败分开" do
    empty = %{@comment | body: %{@comment.body | json: "[]"}}
    invalid = %{@comment | body: %{@comment.body | json: "{"}}

    assert {:ok, %{written_references: []}} =
             Mentions.project_comment(empty, @scope, @operation)

    assert {:error, _} = Mentions.project_comment(invalid, @scope, @operation)
  end
end
