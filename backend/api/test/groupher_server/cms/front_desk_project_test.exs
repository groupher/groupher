defmodule GroupherServer.Test.CMS.FrontDeskProjectTest do
  @moduledoc "锁定已选版本的字段、原始候选和零查询边界。"
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, FrontDesk, Repo}
  alias CMS.Artiment.BodyBag
  alias CMS.ArtimentMentions.Parser
  alias CMS.Model.{Article, ArticleBody, ArticlePublicBody, Comment, CommentBody}

  import Ecto.Query

  @bob %{"type" => "mention", "key" => "user:bob", "children" => [%{"text" => "Bob"}]}
  @url "https://example.org/user/bob"
  @image %{"type" => "img", "assetPublicRef" => "asset_demo", "children" => [%{"text" => ""}]}
  @ast [
    %{
      "type" => "p",
      "id" => "p1",
      "children" => [
        @bob,
        %{"type" => "a", "url" => "/xx/post/12"},
        @bob,
        %{"type" => "a", "url" => "/yy/post/36"},
        %{"type" => "a", "url" => "/xx/doc/4/guide"},
        %{"type" => "link", "href" => "/xx/post/12#comment-9"},
        %{"type" => "mention", "key" => "ticket:77"},
        %{"type" => "a", "url" => @url},
        %{"text" => "/a/asset_text/original"}
      ]
    },
    @image,
    %{"type" => "code_block", "children" => [%{"text" => "@bob /a/asset_code/original"}]},
    @image
  ]
  @structure ~w(written_references mentions references links asset_refs)a

  test "MG0 V1 保留出现顺序和绑定，V2 移动，V3 原样重读，删除与再建" do
    assert {:ok, written} = Parser.mentions(@ast)

    assert {:ok,
            %{
              written_references: ^written,
              mentions: mentions,
              references: refs,
              links: links,
              asset_refs: assets
            }} = FrontDesk.project(@ast, @structure)

    assert [
             %{
               type: :user,
               value: "bob",
               occurrence: %{editor_target_id: "user:bob", normalized_from: "inline_mention"}
             },
             %{type: :post, value: {:article_path, "xx", 12}},
             %{type: :user, value: "bob"},
             %{type: :post, value: {:article_path, "yy", 36}},
             %{type: :doc, value: {:article_path, "xx", 4}},
             %{type: :comment, value: {:comment_path, "xx", :post, 12, 9}},
             %{type: :ticket, value: "77"},
             %{mentioned_scope: :external, mentioned_type: :url, mentioned_url: @url}
           ] = written

    assert Enum.map(written, &{&1.occurrence.block_id, &1.occurrence.path}) ==
             Enum.map(0..7, &{"p1", [0, &1]})

    assert mentions == Enum.map([0, 2, 6], &Enum.at(written, &1))
    assert refs == Enum.take(written, 7)
    assert links == Enum.map([1, 3, 4, 5, 7], &Enum.at(written, &1))

    assert [
             %{public_ref: "asset_demo", usage: :inline, origin: :node, path: [1]},
             %{public_ref: "asset_demo", path: [3]}
           ] = assets

    moved = [%{"type" => "p", "id" => "p2", "children" => [%{"text" => "x"}, @bob]}]

    assert {:ok,
            %{
              written_references: [
                %{type: :user, value: "bob", occurrence: %{block_id: "p2", path: [0, 1]}}
              ]
            }} = result = FrontDesk.project(moved, [:written_references])

    assert FrontDesk.project(moved, [:written_references]) == result
    assert {:ok, %{written_references: []}} = FrontDesk.project([], [:written_references])
    assert FrontDesk.project(moved, [:written_references]) == result
  end

  test "F0 同一份 Plate 输入的边、通知意图、审核、Press 与索引" do
    {community, post, _, user} = mock_article(:post)
    {:ok, bob} = db_insert(:user)

    path = %{
      community: community.slug,
      thread: :post,
      inner_id: article_inner_id(post, community)
    }

    assert {:ok, article} = CMS.FrontDesk.article(path, user)
    ast = put_in(@ast, [Access.at(0), "children", Access.at(0), "key"], "user:#{bob.login}")
    ast = put_in(ast, [Access.at(0), "children", Access.at(2), "key"], "user:#{bob.login}")
    json = Jason.encode!(ast)
    article = %{article | body: %{article.body | json: json}}

    selected = %{
      published_revision_identity: article.snapshot_id,
      ast: ast,
      community_id: community.id,
      mentioned_at: DateTime.utc_now(:second)
    }

    source = %{type: :post, article_id: post.id}
    event = Repo.config()[:telemetry_prefix] ++ [:query]
    id = make_ref()
    :telemetry.attach(id, event, &__MODULE__.record/4, {self(), id})
    on_exit(fn -> :telemetry.detach(id) end)

    {elapsed, result} =
      :timer.tc(fn ->
        {:ok, {:ok, capture}} =
          Repo.transaction(fn ->
            CMS.ArtimentMentions.Capture.execute(source, selected, Ecto.UUID.generate())
          end)

        images = CMS.Review.Media.comment_images(json, community.id)
        press = CMS.Press.Projection.article(community, :post, article)
        {:ok, indexed} = CMS.SearchArtiments.Projection.Article.project(:post, article)
        {capture, images, press, indexed}
      end)

    {capture, images, press, indexed} = result
    queries = query_count(id, 0)
    assert capture.edge_count == 6

    assert Repo.one!(
             from(edge in CMS.Model.Mentions.Edge,
               where:
                 edge.source_endpoint_id == ^capture.source_endpoint_id and
                   edge.target_user_id == ^bob.id,
               select: edge.occurrences_count
             )
           ) == 2

    assert capture.dispatch_result != :no_notifications
    assert images == []
    assert press.content_version == article.snapshot_id
    assert press.markdown == article.body.markdown
    assert indexed.indexed_snapshot_id == article.snapshot_id
    assert indexed.plain_text == article.body.plain_text
    assert indexed.title == press.title
    assert indexed.digest == press.digest
    assert queries > 0

    IO.inspect({article.version, article.snapshot_id, capture.edge_count, queries, elapsed},
      label: "F0 version snapshot edges sql us"
    )
  end

  defp query_count(id, count) do
    receive do
      {^id, _} -> query_count(id, count + 1)
    after
      0 -> count
    end
  end

  test "局部选列的默认 version 与空 toc 不构成加载证据" do
    {community, post, _, user} = mock_article(:post)

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        article_inner_id(post, community),
        mock_comment("projection"),
        user,
        Ecto.UUID.generate()
      )

    {:ok, _} =
      CMS.Comments.update_comment(
        comment,
        mock_comment("projection v2"),
        1,
        user,
        Ecto.UUID.generate()
      )

    query = from(body in CommentBody, where: body.comment_id == ^comment.id)
    full = Repo.one!(query)
    html = Repo.one!(from(body in query, select: struct(body, [:html])))
    json_only = Repo.one!(from(body in query, select: struct(body, [:json])))
    assert json_only.version == 1
    assert full.version == 2

    for source <- [json_only, %Comment{body: json_only}] do
      assert {:error, %{details: %{field: :version, reason: :unavailable}}} =
               FrontDesk.project(source, [:version])
    end

    path = %{
      article: %{
        community: community.slug,
        thread: :post,
        inner_id: article_inner_id(post, community)
      },
      inner_id: comment.inner_id
    }

    assert {:ok, json} = CMS.FrontDesk.comment(path, user, view: :body)
    assert {:ok, loaded} = CMS.FrontDesk.comment(path, user)
    assert {:ok, %{version: 2}} = FrontDesk.project(loaded, [:version])

    assert {:error, %{details: %{field: :toc}}} =
             FrontDesk.project(%{loaded | body: json.body}, [:toc])

    assert {:error, %{details: %{field: :written_references, reason: :unavailable}}} =
             FrontDesk.project(%Comment{}, [:written_references])

    assert html.version == 1
    assert html.markdown_toc == []
    assert {:error, %{details: %{field: :version}}} = FrontDesk.project(html, [:version])
    assert {:ok, %{html: value}} = FrontDesk.project(html, [:html])
    assert value == full.html

    assert {:ok, %{version: version, written_references: []}} =
             FrontDesk.project(json, [:version, :written_references])

    assert version == full.version
    assert {:error, %{details: %{field: :toc}}} = FrontDesk.project(json, [:toc])

    assert {:ok, %{body_hash: hash, digest: digest}} =
             FrontDesk.project(full, [:body_hash, :digest])

    assert {hash, digest} == {full.body_hash, full.digest}
  end

  test "字段矩阵、版本、绑定与合法空值" do
    json = Jason.encode!(@ast)

    doc = %{
      json: json,
      schema_version: 2,
      markdown: "",
      html: "<p/>",
      plain_text: "",
      markdown_toc: %{"items" => []},
      thumbnail: %{}
    }

    id = Ecto.UUID.generate()
    snapshot = Ecto.UUID.generate()

    article = %Article{
      id: id,
      thread: :doc,
      inner_id: 12,
      community: %{slug: "xx", id: 5, locale: "zh"},
      title: "Title",
      snapshot_id: snapshot,
      version: 8,
      digest: "Digest",
      body: doc,
      published_at: ~U[2026-01-01 00:00:00Z],
      updated_at: ~U[2026-01-02 00:00:00Z],
      author: %{user: %{id: 7, login: "alex", email: "private"}},
      community_tags: [],
      article_tags: []
    }

    comment = %Comment{
      id: 4,
      article_id: id,
      inner_id: 9,
      article: article,
      author: article.author.user,
      body: %CommentBody{
        project_selection: :full,
        json: json,
        version: 3,
        body_hash: "hash",
        digest: "comment",
        plain_text: "",
        markdown: "",
        html: "",
        schema_version: 2
      }
    }

    bag = %BodyBag{
      json: json,
      toc: [],
      markdown: "",
      html: "",
      plain_text: "",
      digest: "",
      thumbnail: %{},
      body_hash: "hash"
    }

    formats = ~w(plain_text markdown html toc)a
    documents = formats ++ [:thumbnail] ++ @structure

    for source <- [doc, struct(ArticleBody, doc), struct(ArticlePublicBody, doc)] do
      assert {:ok, values} = FrontDesk.project(source, documents)
      assert Map.keys(values) |> Enum.sort() == Enum.sort(documents)
      assert values.toc == []
      assert {:error, _} = FrontDesk.project(source, [:version])
    end

    for {source, fields} <- [
          {bag, documents ++ [:digest, :body_hash]},
          {article,
           documents ++
             ~w(identity locator title subtitle snapshot_id version digest published_at updated_at author community locale community_tags article_tags)a},
          {comment,
           formats ++ @structure ++ ~w(identity locator author version body_hash digest)a}
        ] do
      assert {:ok, values} = FrontDesk.project(source, fields)
      assert Enum.sort(Map.keys(values)) == Enum.sort(fields)
    end

    assert {:ok,
            %{
              identity: %{id: ^id, thread: :doc},
              locator: locator,
              author: %{id: 7, login: "alex"},
              version: 8,
              subtitle: nil
            }} = FrontDesk.project(article, [:identity, :locator, :author, :version, :subtitle])

    assert locator == %{community: "xx", thread: :doc, inner_id: 12}

    assert {:ok, %{locator: %{article: ^locator, inner_id: 9}, version: 3}} =
             FrontDesk.project(comment, [:locator, :version])

    assert {:error, %{details: %{reason: :unavailable}}} =
             FrontDesk.project(%{article | thread: :post}, [:subtitle])

    assert {:ok, %{title: "Title"}} = FrontDesk.project(%{article | body: nil}, [:title])
    assert {:error, _} = FrontDesk.project(%{article | body: nil}, [:html])
    assert {:error, _} = FrontDesk.project(%{article | community: nil}, [:locator])
    assert {:error, _} = FrontDesk.project(%{comment | article: nil}, [:locator])
    assert {:error, _} = FrontDesk.project(%Article{id: id, thread: :post}, [:title])
    assert {:error, _} = FrontDesk.project(comment, [:html, :title])
    assert {:ok, %{digest: ""}} = FrontDesk.project(bag, [:digest, :digest])
  end

  test "错误整单返回，结构预算及原始 JSON 独立" do
    for source <- [
          [1],
          [%{"type" => "p", "children" => "bad"}],
          List.duplicate(@bob, 20_001),
          Enum.reduce(1..65, @bob, fn _, child -> %{"type" => "p", "children" => [child]} end)
          |> List.wrap()
        ] do
      assert {:error, %{details: %{reason: :invalid}}} = FrontDesk.project(source, [:asset_refs])
    end

    for fields <- [[], ["html"], [:html, :bad]] do
      assert {:error, _} = FrontDesk.project(%BodyBag{}, fields)
    end

    bad = %BodyBag{json: "private broken", html: ""}
    assert {:ok, %{html: ""}} = FrontDesk.project(bad, [:html])

    assert {:error, %{details: %{field: :links, reason: :invalid}}} =
             FrontDesk.project(bad, [:html, :links])

    assert {:error, _} =
             FrontDesk.project(%{bad | json: String.duplicate(" ", 2_097_153)}, [:links])

    assert {:error, _} = FrontDesk.project(%{json: "[]", schema_version: 1}, [:links])
    assert {:error, %{details: %{reason: :unsupported}}} = FrontDesk.project(%Comment{}, [:title])

    assert {:error, %{details: %{reason: :unavailable}}} =
             FrontDesk.project(%Comment{}, [:author])
  end

  test "同一版本普通字段零解码，结构字段一次解码，全程零 SQL" do
    event = [:groupher_server, :front_desk, :project, :decode]
    sql = Repo.config()[:telemetry_prefix] ++ [:query]
    id = make_ref()
    :telemetry.attach_many(id, [event, sql], &__MODULE__.record/4, {self(), id})
    on_exit(fn -> :telemetry.detach(id) end)
    json = Jason.encode!(@ast)
    body = %BodyBag{json: json, plain_text: "text", digest: "digest"}
    assert {:ok, _} = FrontDesk.project(body, [:plain_text, :digest])
    refute_received {^id, _}
    assert {:ok, _} = FrontDesk.project(@ast, @structure)
    refute_received {^id, _}
    {elapsed, result} = :timer.tc(fn -> FrontDesk.project(body, @structure) end)
    assert {:ok, %{written_references: written}} = result
    assert length(written) == 8
    assert_received {^id, ^event}
    refute_received {^id, _}

    IO.puts(
      "F1 bytes=#{byte_size(json)} elapsed_us=#{elapsed} result_bytes=#{:erts_debug.flat_size(result) * :erlang.system_info(:wordsize)}"
    )
  end

  def record(event, _, _, {pid, id}) do
    if self() == pid, do: send(pid, {id, event})
  end
end
