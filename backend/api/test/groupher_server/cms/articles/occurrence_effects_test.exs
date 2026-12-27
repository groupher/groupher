defmodule GroupherServer.Test.CMS.Articles.OccurrenceEffectsTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{Analysis, CMS, Jobs, Performance, PublicCache, Repo}
  alias Analysis.Contribution.Model.UserContribute
  alias CMS.Model.{ArticlePublic, ArticleWorkingCopy, CommandReceipt}
  alias CMS.Outbox.Event
  alias Performance.SqlCapture

  setup do
    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})
    {community, view, _, owner} = mock_article(:post)
    %{community: community, article: Repo.get!(CMS.Model.Article, view.id), owner: owner}
  end

  test "评论投影回滚及跨日重试按原发生日一次入账，过期审核不复活", ctx do
    {:ok, author} = db_insert(:user)
    command = Ecto.UUID.generate()

    assert {:ok, public} =
             CMS.FrontDesk.Article.locate_post_for_comment(
               %{
                 community: ctx.community.slug,
                 thread: :post,
                 inner_id: article_inner_id(ctx.article, ctx.community)
               },
               author
             )

    assert {:ok, _} =
             CMS.Comments.create_published_post_comment(
               public,
               mock_comment("Delayed"),
               author,
               command
             )

    ref = Repo.get_by!(CommandReceipt, command_id: command).operation_ref
    original = Repo.get_by!(Event, event: "comment.post_created", operation_ref: ref)
    assert original.data["record_contribution"]
    assert {:ok, occurred, 0} = DateTime.from_iso8601(original.data["occurred_at"])
    # 模拟延迟到次日的原始发生，保留同一命令与收件人。
    previous = DateTime.add(occurred, -86_400)

    original =
      Repo.update!(
        Ecto.Changeset.change(original,
          data: Map.put(original.data, "occurred_at", DateTime.to_iso8601(previous))
        )
      )

    day = DateTime.to_date(previous)

    assert {:error, :rollback} =
             Repo.transact_result(fn ->
               assert {:ok, :applied} = CMS.Comments.PostCreated.project(original)
               {:error, :rollback}
             end)

    refute Repo.reload!(original).projections_applied_at
    refute Repo.get_by(UserContribute, user_id: author.id, date: day)

    refute Repo.exists?(
             from(e in Event, where: e.event == "cms.artiment_review" and e.operation_ref == ^ref)
           )

    {result, sql} =
      SqlCapture.capture("comment", "projection", fn ->
        CMS.Comments.PostCreated.project(original)
      end)

    assert {:ok, :applied} = result

    IO.inspect({SqlCapture.counts(sql.queries)["sql-count"], sql.elapsedUs},
      label: "comment projection SQL"
    )

    assert {:ok, :already_applied} = CMS.Comments.PostCreated.project(original)
    assert Repo.reload!(original).projections_applied_at
    assert Repo.get_by!(UserContribute, user_id: author.id, date: day).count == 1
    refute Repo.get_by(UserContribute, user_id: author.id, date: DateTime.to_date(occurred))

    refute Repo.exists?(
             from(e in Event,
               where: e.event == "cms.artiment_review" and e.operation_ref == ^ref
             )
           )
  end

  test "编辑后迟到的首发缓存按原选版和原路径交接，重放不重建子任务", ctx do
    original = Repo.get_by!(Event, event: "article.published", resource_id: ctx.article.id)
    public = Repo.get!(ArticlePublic, ctx.article.id)
    assert original.data["snapshot_id"] == public.snapshot_id
    work = Repo.get_by!(ArticleWorkingCopy, article_id: ctx.article.id, scope_type: :default)
    body = mock_body_bag(mock_rich_text("Reason for a second selection"))

    assert {:ok, edited} =
             CMS.Articles.save_working_copy(
               ctx.article,
               ctx.community,
               work.id,
               %{body_bag: body},
               work.revision,
               ctx.owner,
               Ecto.UUID.generate()
             )

    command = Ecto.UUID.generate()

    assert {:ok, %{public: current}} =
             CMS.Articles.publish_article(
               ctx.article,
               ctx.community,
               %{working_copy_id: work.id, revision: edited.revision},
               public.snapshot_id,
               ctx.owner,
               command
             )

    refute current.snapshot_id == public.snapshot_id
    ref = Repo.get_by!(CommandReceipt, command_id: command).operation_ref
    updated = Repo.get_by!(Event, event: "article.updated", operation_ref: ref)
    assert {:ok, %{registered: newest}} = CMS.Articles.Effects.dispatch(updated)

    {outcome, sql} =
      SqlCapture.capture("article", "cache", fn ->
        CMS.Articles.Effects.dispatch(original)
      end)

    assert {:ok, %{registered: first}} = outcome

    IO.inspect({SqlCapture.counts(sql.queries)["sql-count"], sql.elapsedUs},
      label: "cache fanout SQL"
    )

    assert {:ok, %{registered: ^first}} = CMS.Articles.Effects.dispatch(original)
    assert Map.keys(first) |> Enum.sort() == [:cdn, :press, :search]
    refute first.cdn == newest.cdn
    assert %{data: data} = Repo.get!(Event, first.cdn)
    assert data["snapshot_id"] == public.snapshot_id
    assert data["source_event"] == "article.published"
    assert data["community"] == ctx.community.slug
    assert {:ok, tags} = PublicCache.scope_tags(:article_published, data)
    assert PublicCache.Tags.article_detail(ctx.community.slug, :post, data["inner_id"]) in tags
    assert Repo.get!(Event, newest.cdn).data["snapshot_id"] == current.snapshot_id
    assert Repo.get!(ArticlePublic, ctx.article.id).snapshot_id == current.snapshot_id
    assert Repo.get!(Event, first.search).resource_id == ctx.article.id
    assert Repo.get!(Event, first.press).resource_id == to_string(ctx.community.id)
    assert Repo.get!(Event, first.cdn).worker == inspect(Jobs.CMSOutboxCDN)
  end
end
