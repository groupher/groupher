defmodule GroupherServer.Test.CMS.FrontDeskProjectTest do
  @moduledoc "锁定已选版本的字段、原始候选和零查询边界。"
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, EventHub, FrontDesk, Messaging, Repo}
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

  test "F5 同源发布校验 MG1、审核、Press 与索引" do
    {community, target, attrs, user} = mock_article(:post)
    {:ok, bob} = db_insert(:user, %{login: "bob"})

    for ref <- ~w(asset_demo asset_text asset_code) do
      %CMS.Model.CommunityAsset{}
      |> CMS.Model.CommunityAsset.changeset(%{
        community_id: community.id,
        url: "https://assets.example/a/#{ref}/original",
        public_ref: ref,
        size_bytes: 1024,
        mime_type: "image/png",
        asset_type: :image,
        status: :active,
        storage: "r2",
        storage_key: "communities/#{community.id}/#{ref}/original",
        content_hash: "sha256:#{ref}"
      })
      |> Repo.insert!()
    end

    image = Map.put(@image, "url", "https://assets.example/a/asset_demo/original")
    ast = List.replace_at(@ast, 1, image) |> List.replace_at(3, image)
    json = Jason.encode!(ast)
    attrs = attrs |> Map.delete(:body) |> Map.put(:body_bag, mock_body_bag(json))
    opts = [command_id: Ecto.UUID.generate()]

    before = Repo.aggregate(CMS.Model.ArticleAssetRef, :count)

    assert {:error, :unconfirmed_mention_target} =
             sample(:rejected, json, fn ->
               CMS.Articles.create_and_publish_article(community, :post, attrs, user, opts)
             end)

    assert Repo.aggregate(CMS.Model.ArticleAssetRef, :count) == before

    refute Repo.exists?(
             from(r in CMS.Model.Mentions.Relation, where: r.target_user_id == ^bob.id)
           )

    {other, other_post, _, _} = mock_article(:post)
    {_, doc, _, _} = mock_article(:doc, community, user)
    post_path = "/#{community.slug}/post/#{article_inner_id(target, community)}"
    other_path = "/#{other.slug}/post/#{article_inner_id(other_post, other)}"
    doc_path = "/#{community.slug}/doc/#{article_inner_id(doc, community)}"

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               community,
               :post,
               article_inner_id(target, community),
               mock_comment("F5 target"),
               user,
               Ecto.UUID.generate()
             )

    ticket = published_ticket(community, target, user)

    ast =
      ast
      |> put_in([Access.at(0), "children", Access.at(1), "url"], post_path)
      |> put_in([Access.at(0), "children", Access.at(3), "url"], other_path)
      |> put_in([Access.at(0), "children", Access.at(4), "url"], doc_path)
      |> put_in(
        [Access.at(0), "children", Access.at(5), "href"],
        "#{post_path}#comment-#{comment.inner_id}"
      )
      |> put_in([Access.at(0), "children", Access.at(6), "key"], "ticket:#{ticket.id}")

    json = Jason.encode!(ast)
    attrs = Map.put(attrs, :body_bag, mock_body_bag(json))
    opts = [command_id: Ecto.UUID.generate()]

    assert {:ok, %{article: post, snapshot: snapshot}} =
             sample(:publish, json, fn ->
               CMS.Articles.create_and_publish_article(community, :post, attrs, user, opts)
             end)

    path = %{
      community: community.slug,
      thread: :post,
      inner_id: article_inner_id(post, community)
    }

    assert {:ok, article} = sample(:read, json, fn -> CMS.FrontDesk.article(path, user) end)
    assert article.snapshot_id == snapshot.id
    assert article.body.json == json
    assert {:ok, candidates} = Parser.mentions(ast)
    assert length(candidates) == 8
    assert Enum.map(candidates, & &1.occurrence.path) == Enum.map(0..7, &[0, &1])
    assert Enum.map(article.asset_refs, &{&1.usage, &1.position}) == [{:inline, 1}, {:inline, 3}]

    refute Repo.get_by(CMS.Model.Mentions.Endpoint, article_id: post.id)

    relations =
      Repo.all(from(r in CMS.Model.Mentions.Relation, where: r.source_article_id == ^post.id))

    assert length(relations) == 7
    assert Enum.all?(relations, &(&1.snapshot_id == snapshot.id))

    assert Enum.sort(
             Enum.flat_map(
               relations,
               &Enum.map(&1.positions["items"], fn item -> item["path"] end)
             )
           ) ==
             Enum.map(0..7, &[0, &1])

    assert [mention] = Enum.filter(relations, &(&1.target_user_id == bob.id))
    assert mention.occurrences_count == 2
    assert Enum.map(mention.positions["items"], & &1["path"]) == [[0, 0], [0, 2]]

    receipt = Repo.get_by!(CMS.Model.Mentions.Receipt, instance_id: mention.id)
    assert receipt.scope_type == :binding

    publication =
      Repo.get_by!(CMS.Model.PostPublication, target_ref: post.id, community_id: community.id)

    assert receipt.scope_ref == publication.scope_ref
    assert receipt.occurrence_ref == publication.occurrence_ref
    assert receipt.source_type == :post
    assert receipt.source_ref == post.id
    assert receipt.selection_ref == snapshot.id
    assert receipt.recipient_id == bob.id
    assert receipt.occurrence_type == :publication

    origin =
      Repo.one!(
        from(e in EventHub.Model.Event,
          where:
            e.type == "post_first_visible" and
              fragment("?->>'occurrence_ref'", e.payload) == ^receipt.occurrence_ref
        )
      )

    assert %{
             "target_ref" => target_ref,
             "selection_ref" => selection_ref,
             "scope_ref" => scope_ref
           } = origin.payload

    assert {target_ref, selection_ref, scope_ref} ==
             {post.id, snapshot.id, receipt.scope_ref}

    delivery =
      Repo.get_by!(EventHub.Model.Event,
        type: "article_first_mention_delivery",
        causation_id: origin.id
      )

    assert delivery.operation_ref == origin.operation_ref

    assert delivery.payload == %{
             "origin_ref" => origin.id,
             "recipient_id" => bob.id,
             "change_ref" => origin.operation_ref
           }

    outbox =
      Repo.get_by!(CMS.Outbox.Event, event: "article.inbox_delivery", resource_id: delivery.id)

    assert outbox.operation_ref == origin.operation_ref
    assert outbox.worker == inspect(GroupherServer.Jobs.CMSMentionNotifier)
    assert outbox.resource_type == "article_notice"
    assert outbox.dedupe_key == CMS.Outbox.DedupeKey.encode([delivery.id])
    assert outbox.data == %{"origin_ref" => delivery.id}

    refute Repo.get_by(CMS.Outbox.Event, event: "mention.notify", resource_id: "post:#{post.id}")

    assert [%{immutable_version: "sha256:asset_demo"}, %{immutable_version: "sha256:asset_demo"}] =
             CMS.Review.Media.article_snapshot_images(snapshot.id, :all)

    images =
      sample(:review, json, fn ->
        CMS.Review.Media.comment_images(article.body.json, community.id)
      end)

    assert Enum.map(images, & &1.immutable_version) ==
             ~w(sha256:asset_text sha256:asset_demo sha256:asset_code)

    press =
      sample(:press, json, fn -> CMS.Press.Projection.article(community, :post, article) end)

    assert {:ok, indexed} =
             sample(:search, json, fn ->
               CMS.SearchArtiments.Projection.Article.project(:post, article)
             end)

    requests = Repo.all(from(r in CMS.Model.ArtimentReview, where: r.article_id == ^post.id))
    assert requests != []

    for request <- requests do
      assert request.payload["text"]["body"] == attrs.body_bag.plainText

      assert Enum.map(request.payload["images"], & &1["immutable_version"]) ==
               ~w(sha256:asset_demo sha256:asset_demo)
    end

    assert {:ok, _} =
             Messaging.update_direct_preferences(bob, Ecto.UUID.generate(), %{
               enabled: true,
               generation: 0
             })

    assert {:ok, published_comment} =
             sample(:comment, json, fn ->
               CMS.Comments.create_comment(
                 community,
                 :post,
                 path.inner_id,
                 attrs.body_bag,
                 user,
                 Ecto.UUID.generate()
               )
             end)

    stored = Repo.get_by!(CommentBody, comment_id: published_comment.id)
    assert stored.json == json
    event = Repo.get_by!(CMS.Outbox.Event, resource_id: post.id, event: "comment.post_created")
    assert event.data["review"]["body_version"] == stored.version
    assert event.data["review"]["body_hash"] == stored.body_hash

    assert Enum.map(event.data["review"]["images"], & &1["immutable_version"]) ==
             ~w(sha256:asset_text sha256:asset_demo sha256:asset_code)

    assert [comment_mention] =
             Repo.all(
               from(r in CMS.Model.Mentions.Relation,
                 where:
                   r.source_comment_id == ^published_comment.id and r.target_user_id == ^bob.id
               )
             )

    assert comment_mention.comment_version == stored.version
    assert comment_mention.comment_body_hash == stored.body_hash
    assert comment_mention.positions == mention.positions
    refute event.data["mention_notification"]

    origin =
      Repo.get_by!(EventHub.Model.Event,
        type: "post_comment_noticed",
        operation_ref: event.operation_ref
      )

    assert %{
             "comment_id" => comment_id,
             "recipient_id" => recipient_id,
             "relation_ref" => relation_ref,
             "selection_ref" => version,
             "body_hash" => hash
           } = origin.payload

    assert {comment_id, recipient_id, relation_ref, version, hash} ==
             {published_comment.id, bob.id, comment_mention.id, stored.version, stored.body_hash}

    assert %CMS.Outbox.Event{
             operation_ref: operation,
             data: %{"origin_ref" => origin_id}
           } =
             Repo.get_by!(CMS.Outbox.Event,
               event: "comment.inbox_delivery",
               resource_id: origin.id
             )

    assert {operation, origin_id} == {event.operation_ref, origin.id}

    assert %{body_digest: digest} =
             CMS.Snapshot.Query.load_summaries(:comment, :post, [published_comment.id])[
               published_comment.id
             ]

    assert digest == String.slice(stored.digest, 0, 120)

    assert press.content_version == snapshot.id
    assert press.markdown == attrs.body_bag.markdown
    assert press.html == attrs.body_bag.html
    assert indexed.indexed_snapshot_id == snapshot.id
    assert indexed.plain_text == attrs.body_bag.plainText
    assert indexed.title == press.title
    assert indexed.digest == press.digest
    IO.inspect({byte_size(json), article.version, snapshot.id}, label: "F5 input")
  end

  defp published_ticket(community, post, user) do
    grants =
      Map.new(
        ~w(ticket.create ticket.link_source ticket.read_internal ticket.update ticket.transition ticket.assign ticket.manage_case ticket.manage_visibility),
        &{&1, true}
      )

    member =
      Repo.get_by(CMS.Model.CommunityAdmin, user_id: user.id, community_id: community.id) ||
        %CMS.Model.CommunityAdmin{}

    member
    |> CMS.Model.CommunityAdmin.changeset(%{
      user_id: user.id,
      community_id: community.id,
      permissions: Map.merge(member.permissions || %{}, grants)
    })
    |> Repo.insert_or_update!()

    assert {:ok, ticket} =
             CMS.Tickets.create_from_post(
               community,
               post.id,
               %{title: "Referenced ticket", digest: "Draft summary"},
               user,
               Ecto.UUID.generate()
             )

    assert {:ok, draft} = CMS.Tickets.internal_ticket(community, ticket.id, user)

    run = fn ->
      CMS.Tickets.publish(
        community,
        ticket.id,
        "Approved",
        draft.working_copy_revision,
        draft.lifecycle_version,
        draft.workflow_version,
        user,
        Ecto.UUID.generate(),
        CMS.Tickets.Publication.preview_anchor(community, ticket.id)
      )
    end

    assert {:ok, _} = run.()
    ticket
  end

  defp sample(stage, _json, fun) do
    id = make_ref()
    event = Repo.config()[:telemetry_prefix] ++ [:query]
    decode = [:groupher_server, :front_desk, :project, :decode]
    :telemetry.attach_many(id, [event, decode], &__MODULE__.record/4, {self(), id})

    try do
      {:memory, before_bytes} = Process.info(self(), :memory)
      {elapsed, result} = :timer.tc(fun)
      {:memory, after_bytes} = Process.info(self(), :memory)
      {queries, decodes} = query_count(id, 0, 0)
      assert decodes == Map.get(%{publish: 2, rejected: 2, comment: 1}, stage, 0)
      IO.inspect({stage, queries, decodes}, label: "F5")
      IO.inspect({stage, queries, elapsed, before_bytes, after_bytes}, label: "F0")
      result
    after
      :telemetry.detach(id)
    end
  end

  defp query_count(id, count, decodes) do
    receive do
      {^id, [:groupher_server, :front_desk, :project, :decode]} ->
        query_count(id, count, decodes + 1)

      {^id, _} ->
        query_count(id, count + 1, decodes)
    after
      0 -> {count, decodes}
    end
  end

  test "真实详情、identity 和 Lite 按绑定投影，撤权后拒绝读取" do
    {community, post, _, user} = mock_article(:post)
    {:ok, other} = mock_community(user)

    assert {:ok, {:ok, _}} =
             Repo.transaction(fn ->
               CMS.Articles.BindingPersist.mirror(post, other, Ecto.UUID.generate())
             end)

    for scope <- [community, other] do
      path = %{community: scope.slug, thread: :post, inner_id: article_inner_id(post, scope)}
      assert {:ok, detail} = FrontDesk.article(path)
      assert {:ok, identity} = FrontDesk.article(path, view: :identity)
      assert {:ok, lite} = FrontDesk.article_lite(path)

      assert {:ok, %{locator: ^path, identity: %{id: id}}} =
               FrontDesk.project(identity, [:identity, :locator])

      assert id == post.id

      assert {:ok, %{locator: ^path, title: title, snapshot_id: snapshot}} =
               FrontDesk.project(lite, [:locator, :title, :snapshot_id])

      assert {:ok, %{title: ^title, snapshot_id: ^snapshot, plain_text: text}} =
               FrontDesk.project(detail, [:title, :snapshot_id, :plain_text])

      assert text == detail.body.plain_text
      assert {:error, _} = FrontDesk.project(identity, [:author])
      assert {:error, _} = FrontDesk.project(lite, [:html])
    end

    Repo.insert!(%CMS.Model.ArticleReviewBlock{
      article_id: post.id,
      type: :human_review_hold,
      source: :request,
      source_ref: Ecto.UUID.generate(),
      applied_at: DateTime.utc_now(:second)
    })

    assert {:error, _} = FrontDesk.article(post.id, community: community)
    assert {:error, _} = FrontDesk.article(post.id, community: other, view: :identity)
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

    fields = [:version, :body_hash, :plain_text]
    partial = Repo.one!(from(body in query, select: struct(body, ^fields)))
    selected = %{partial | project_selection: :search}
    assert {:ok, projected} = FrontDesk.project(selected, fields)
    assert projected == Map.take(full, fields)

    assert {:error, %{details: %{field: :html, reason: :unavailable}}} =
             FrontDesk.project(selected, [:html])

    assert {:error, %{details: %{field: :version, reason: :unavailable}}} =
             FrontDesk.project(partial, fields)

    assert {:error, %{details: %{field: :plain_text, reason: :unavailable}}} =
             FrontDesk.project(%{selected | plain_text: nil}, fields)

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
