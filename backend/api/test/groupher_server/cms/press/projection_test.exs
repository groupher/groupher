defmodule GroupherServer.Test.CMS.Press.ProjectionTest do
  @moduledoc """
  验证 Press 只消费已授权的公开详情和绑定标签。

      FrontDesk 公开详情 -> Project 普通字段 -> Press 输出
  """

  use GroupherServer.TestMate, async: false

  alias GroupherServer.CMS
  alias CMS.Model.{ArticlePublic, ArticleWorkingCopy}
  alias CMS.Press.Projection

  test "双绑定隔离路径和标签，空摘要与已生成正文逐字段一致" do
    {first, post, _, user} = mock_article(:post)
    {:ok, other} = mock_community(user)
    {_, _, _, _} = mock_article(:post, other, user)

    assert {:ok, _} =
             CMS.Articles.mirror(other, post.id, [], user, first, Ecto.UUID.generate())

    for community <- [first, other] do
      {:ok, tag} =
        CMS.Communities.create_tag(
          community,
          :post,
          mock_attrs(:community_tag),
          user,
          Ecto.UUID.generate()
        )

      binding = Repo.get_by!(ArticleBinding, article_id: post.id, community_id: community.id)

      assert {:ok, {:ok, _}} =
               Repo.transaction(fn -> CMS.Articles.Bindings.Tags.replace(binding, [tag.id]) end)
    end

    Repo.update_all(from(row in ArticlePublic, where: row.article_id == ^post.id),
      set: [digest: ""]
    )

    results =
      for community <- [first, other] do
        path = press_path(post, community)
        assert {:ok, detail} = CMS.FrontDesk.article(path)
        assert {:ok, output} = CMS.Press.article(path)
        assert output.article_id == post.id
        assert output.canonical_path == "/#{community.slug}/post/#{path.inner_id}"
        assert output.canonical_url == output.canonical_origin <> output.canonical_path
        assert output.digest == ""
        assert output.content_version == detail.snapshot_id
        assert output.html == detail.body.html
        assert output.markdown == detail.body.markdown
        assert output.published_at == detail.published_at
        assert output.updated_at == detail.public_updated_at

        assert output.author == %{
                 login: user.login,
                 name: user.nickname || user.login,
                 avatar: user.avatar
               }

        assert output.tags == Enum.map(detail.community_tags, &Map.take(&1, [:title, :slug]))
        assert length(output.tags) == 1
        assert {:ok, %{items: items}} = CMS.Press.site_manifest(community)
        item = Enum.find(items, &(&1.item_id == post.id))
        assert item.tags == output.tags
        assert item.canonical_url == output.canonical_url
        assert item.content_version == output.content_version
        assert item.html == output.html
        output
      end

    [left, right] = results
    assert left.content_version == right.content_version
    refute left.tags == right.tags
    refute left.canonical_path == right.canonical_path
  end

  test "未发布草稿保持原版，发布后文章、Feed 和 manifest 切换到同一新版本" do
    {community, post, _, user} = mock_article(:post)
    path = press_path(post, community)

    assert {:ok, _} =
             CMS.Press.update_config(
               community,
               %{feed_enabled: true, feed_count: 5, feed_threads: [:post]},
               user,
               Ecto.UUID.generate()
             )

    assert {:ok, original} = CMS.Press.article(path)
    assert {:ok, before_feed} = CMS.Press.thread_rss_feed(community, :post)
    assert {:ok, before_manifest} = CMS.Press.site_manifest(community)

    article = Repo.get!(Article, post.id)
    work = Repo.get_by!(ArticleWorkingCopy, article_id: post.id)
    bag = mock_body_bag(mock_rich_text("F3 新发布正文"))

    assert {:ok, saved} =
             CMS.Articles.save_working_copy(
               article,
               community,
               work.id,
               %{title: "F3 公开标题", body_bag: bag},
               work.revision,
               user,
               Ecto.UUID.generate()
             )

    assert {:ok, ^original} = CMS.Press.article(path)

    assert {:ok, %{public: public}} =
             CMS.Articles.publish_article(
               article,
               community,
               %{working_copy_id: work.id, revision: saved.revision},
               original.content_version,
               user,
               Ecto.UUID.generate()
             )

    assert {:ok, current} = CMS.Press.article(path)
    assert current.content_version == public.snapshot_id
    refute current.content_version == original.content_version
    assert current.title == public.title
    assert current.markdown == bag.markdown
    assert current.html == bag.html
    assert {:ok, feed} = CMS.Press.thread_rss_feed(community, :post)
    assert {:ok, manifest} = CMS.Press.site_manifest(community)
    refute before_feed.feed_revision == feed.feed_revision
    refute before_manifest.site_revision == manifest.site_revision
    assert [item] = feed.items
    assert manifest.items == [item]
    assert item.content_version == current.content_version
    assert item.html == current.html
    refute Map.has_key?(item, :markdown)
  end

  test "直接投影零 SQL、零 AST 解码，缺必要格式时整批失败" do
    {community, post, _, user} = mock_article(:post)
    assert {:ok, detail} = CMS.FrontDesk.article(press_path(post, community))

    assert {:ok, _} =
             CMS.Press.update_config(
               community,
               %{feed_enabled: true, feed_count: 5, feed_threads: [:post]},
               user,
               Ecto.UUID.generate()
             )

    malformed = %{detail | body: %{detail.body | json: "invalid JSON"}}
    missing = %{malformed | body: %{malformed.body | html: nil}}
    html_only = %{malformed | body: %{malformed.body | markdown: nil}}
    ref = make_ref()
    sql = Repo.config()[:telemetry_prefix] ++ [:query]
    decode = [:groupher_server, :front_desk, :project, :decode]
    :ok = :telemetry.attach_many(ref, [sql, decode], &__MODULE__.record/4, {self(), ref})

    try do
      {elapsed, result} = :timer.tc(fn -> Projection.article(community, :post, malformed) end)
      assert result.html == detail.body.html
      assert result.markdown == detail.body.markdown
      assert Projection.feed_item(community, :post, html_only).html == detail.body.html

      assert {:error, %{details: %{field: :markdown}}} =
               Projection.article(community, :post, html_only)

      assert {:error, %{details: %{field: :html}}} =
               Projection.feed_item(community, :post, missing)

      refute_received {^ref, _}

      if System.get_env("MEH03_F3_REPORT") == "1" do
        IO.inspect({elapsed, :erts_debug.flat_size(result) * :erlang.system_info(:wordsize)},
          label: "F3 projection us/bytes"
        )
      end
    after
      :telemetry.detach(ref)
    end

    hydrate = fn _ -> {:ok, [detail, missing]} end

    assert {:error, %{details: %{field: :html}}} =
             CMS.Press.site_manifest(community, hydrate_articles: hydrate)

    assert {:error, %{details: %{field: :html}}} =
             CMS.Press.thread_rss_feed(community, :post, hydrate_articles: hydrate)
  end

  defp press_path(post, community) do
    binding = Repo.get_by!(ArticleBinding, article_id: post.id, community_id: community.id)
    %{community: community.slug, thread: :post, inner_id: binding.inner_id}
  end

  def record(event, _, _, {owner, ref}) do
    if self() == owner or owner in Process.get(:"$callers", []) do
      send(owner, {ref, event})
    end
  end
end
