defmodule GroupherServer.Test.CMS.FrontDeskTest do
  @moduledoc false

  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, FrontDesk, Repo}

  setup do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, ~m(owner community)a}
  end

  test "community reads use the public policy by default", ~m(community)a do
    assert {:ok, loaded} = CMS.FrontDesk.community(community.slug)
    assert loaded.id == community.id
  end

  test "community stable refs remain readable when the public slug changes", ~m(community)a do
    ref = community.ref

    changed =
      Ecto.Changeset.change(community, slug: "renamed-#{System.unique_integer([:positive])}")

    assert {:ok, _} = GroupherServer.Repo.update(changed)

    assert {:ok, loaded} = CMS.FrontDesk.community({:ref, ref})
    assert loaded.id == community.id
    assert loaded.ref == ref
    assert {:error, _} = CMS.FrontDesk.community({:ref, "cm_missing"})
  end

  test "community reads accept an explicit management actor and mode", ~m(owner community)a do
    assert {:ok, loaded} = CMS.FrontDesk.community(community.slug, owner, mode: :admin)
    assert loaded.id == community.id
  end

  test "community reads reject unsupported modes", ~m(owner community)a do
    assert {:error, %ErrorCat.Error{reason: :unknown_policy_mode}} =
             CMS.FrontDesk.community(community.slug, owner, mode: :test)
  end

  test "thread_of/1 does not infer a Doc thread from Article id alone" do
    assert {:error, %ErrorCat.Error{}} =
             CMS.FrontDesk.thread_of(%{article_id: Ecto.UUID.generate()})
  end

  test "articles/2 reads selected hidden Articles by stable ID without exposing them publicly" do
    {community, first, _, author} = mock_article(:post)
    {_community, second, _, _} = mock_article(:post, community, author)
    first_id = first.id
    second_id = second.id
    missing_id = Ecto.UUID.generate()

    assert {:ok, [one, two]} =
             CMS.FrontDesk.article([first_id, missing_id, second_id], mode: :internal)

    assert [one.id, two.id] == [first_id, second_id]

    assert {:ok, [one, duplicate]} =
             CMS.FrontDesk.article([first_id, first_id], mode: :internal)

    assert one.id == duplicate.id

    GroupherServer.Repo.insert!(%CMS.Model.ArticleReviewBlock{
      article_id: second_id,
      type: :human_review_hold,
      source: :request,
      source_ref: Ecto.UUID.generate(),
      applied_at: DateTime.utc_now(:second)
    })

    assert {:ok, [one, two]} = CMS.FrontDesk.article([first_id, second_id], mode: :internal)
    assert [one.id, two.id] == [first_id, second_id]

    first_binding =
      GroupherServer.Repo.get_by!(CMS.Model.ArticleBinding,
        article_id: first_id,
        community_id: community.id
      )

    second_binding =
      GroupherServer.Repo.get_by!(CMS.Model.ArticleBinding,
        article_id: second_id,
        community_id: community.id
      )

    first_path = %{
      community: community.slug,
      thread: :post,
      inner_id: first_binding.inner_id
    }

    second_path = %{first_path | inner_id: second_binding.inner_id}

    assert {:ok, [%CMS.Model.Article{id: ^first_id, community: loaded_community}]} =
             CMS.FrontDesk.article([first_path, second_path])

    assert loaded_community.id == community.id

    assert {:ok, [%CMS.Model.Article{id: ^first_id}]} =
             FrontDesk.article([second_path, first_path])

    assert {:ok, []} = FrontDesk.article([])

    assert {:error, %ErrorCat.Error{reason: :batch_limit_exceeded}} =
             FrontDesk.article(List.duplicate(first_path, 101))

    assert {:error, %ErrorCat.Error{reason: :batch_limit_exceeded}} =
             CMS.FrontDesk.article(List.duplicate(first_path, 101))

    assert {:error, %ErrorCat.Error{reason: :batch_limit_exceeded}} =
             CMS.FrontDesk.article(List.duplicate(first_id, 101), mode: :internal)

    assert {:ok, []} = CMS.FrontDesk.article([], mode: :internal)

    assert {:error, %ErrorCat.Error{reason: :invalid_body}} =
             CMS.FrontDesk.article([first_id], mode: :unknown)
  end

  test "comment targets reuse the public scope without loading display fields" do
    {community, article, _, author} = mock_article(:post)
    {:ok, viewer} = db_insert(:user)
    article_number = article_inner_id(article, community)

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               community,
               :post,
               article_number,
               mock_comment("Review target"),
               author,
               Ecto.UUID.generate()
             )

    path = %{
      article: %{community: community.slug, thread: :post, inner_id: article_number},
      inner_id: comment.inner_id
    }

    {full, full_queries} = capture_queries(fn -> CMS.FrontDesk.comment(path, viewer) end)

    assert {:ok,
            %{
              id: id,
              author: %GroupherServer.Accounts.Model.User{},
              body: %CMS.Model.CommentBody{},
              request_community_id: request_community_id
            }} = full

    assert request_community_id == community.id
    assert {:ok, body} = CMS.FrontDesk.comment(path, viewer, view: :body)
    refute Map.has_key?(body, :request_community_id)

    {identity, identity_queries} =
      capture_queries(fn -> CMS.FrontDesk.comment(path, viewer, view: :identity) end)

    assert {:ok, %{comment_id: ^id, thread: :post, community: %{id: community_id}}} = identity
    assert community_id == community.id

    assert Enum.sort(Enum.map(full_queries, &elem(&1, 0))) == ~w(articles comments communities)
    assert length(identity_queries) == 2

    assert Enum.any?(identity_queries, fn {_, sql} ->
             String.contains?(sql, ["articles", "comments"]) and
               String.contains?(sql, "LEFT OUTER JOIN")
           end)

    assert Enum.any?(full_queries, fn {_, sql} ->
             String.contains?(sql, "comment_bodies") and String.contains?(sql, ~s("users"))
           end)

    refute Enum.any?(identity_queries, fn {_, sql} ->
             String.contains?(sql, ["comment_bodies", ~s("users")])
           end)

    comment = %{comment | request_community_slug: community.slug}
    {parent, parent_queries} = capture_queries(fn -> FrontDesk.article_of(comment) end)

    assert {:ok, %CMS.Model.Article{id: parent_id, community: %{id: ^community_id}, body: nil}} =
             parent

    assert parent_id == article.id
    assert Enum.sort(Enum.map(parent_queries, &elem(&1, 0))) == ~w(articles communities)

    GroupherServer.Repo.insert!(%CMS.Model.ArticleReviewBlock{
      article_id: article.id,
      type: :human_review_hold,
      source: :request,
      source_ref: Ecto.UUID.generate(),
      applied_at: DateTime.utc_now(:second)
    })

    assert {:error, _} = CMS.FrontDesk.comment(path, viewer)
    assert {:error, _} = CMS.FrontDesk.comment(path, viewer, view: :identity)
    assert {:error, _} = FrontDesk.article_of(comment)
  end

  test "comments/2 resolves public paths and internal stable IDs in batches",
       ~m(owner community)a do
    {_community, article, _, _} = mock_article(:post, community, owner)

    binding =
      GroupherServer.Repo.get_by!(CMS.Model.ArticleBinding,
        article_id: article.id,
        community_id: community.id
      )

    {:ok, first} =
      CMS.Comments.create_comment(
        community,
        :post,
        binding.inner_id,
        mock_comment("First FrontDesk batch comment"),
        owner,
        Ecto.UUID.generate()
      )

    {:ok, second} =
      CMS.Comments.create_comment(
        community,
        :post,
        binding.inner_id,
        mock_comment("Second FrontDesk batch comment"),
        owner,
        Ecto.UUID.generate()
      )

    assert {:ok, [one, two]} =
             CMS.FrontDesk.comment([first.id, Ecto.UUID.generate(), second.id], mode: :internal)

    assert [one.comment.id, two.comment.id] == [first.id, second.id]

    assert {:ok, [one, duplicate]} =
             CMS.FrontDesk.comment([first.id, first.id], mode: :internal)

    assert one.comment.id == duplicate.comment.id

    path = %{
      article: %{community: community.slug, thread: :post, inner_id: binding.inner_id},
      inner_id: first.inner_id
    }

    assert {:ok, [%{comment: %{id: id}}]} = CMS.FrontDesk.comment([path])
    assert id == first.id
    assert {:ok, []} = CMS.FrontDesk.comment([], mode: :internal)

    assert {:error, %ErrorCat.Error{reason: :invalid_body}} =
             CMS.FrontDesk.comment(List.duplicate(first.id, 101), mode: :internal)
  end

  test "published Article paths and UUIDs share details without an intermediate binding read" do
    {community, article, _, author} = mock_article(:post)

    path = %{
      community: community.slug,
      thread: :post,
      inner_id: article_inner_id(article, community)
    }

    {by_path, path_sql} = capture_queries(fn -> FrontDesk.article(path) end)

    {by_id, id_sql} =
      capture_queries(fn -> FrontDesk.article(article.id, community: community) end)

    assert {:ok, detail} = by_path
    assert {:ok, same} = by_id
    assert Map.drop(same, [:community]) == Map.drop(detail, [:community])
    assert same.community.id == detail.community.id
    assert is_map(detail.body)
    assert Enum.count(id_sql, &(elem(&1, 0) == "articles")) == 1
    refute Enum.any?(id_sql, &(elem(&1, 0) == "article_bindings"))
    assert Enum.count(path_sql, &(elem(&1, 0) == "articles")) == 1
    refute Enum.any?(path_sql, &(elem(&1, 0) == "article_bindings"))
    IO.puts("FrontDesk SQL: published UUID=#{length(id_sql)}, path=#{length(path_sql)}")

    {:ok, renamed} =
      community |> Ecto.Changeset.change(aka: "alias-#{community.id}") |> Repo.update()

    assert {:ok, alias_detail} = FrontDesk.article(%{path | community: renamed.aka})
    assert alias_detail.id == detail.id
    assert alias_detail.community.slug == community.slug

    {:ok, destination} = mock_community(author)

    assert {:ok, {:ok, _}} =
             Repo.transaction(fn ->
               CMS.Articles.BindingPersist.mirror(article, destination, Ecto.UUID.generate())
             end)

    destination_path = %{
      path
      | community: destination.slug,
        inner_id: article_inner_id(article, destination)
    }

    assert {:ok, mirrored_path} = FrontDesk.article(destination_path)
    assert {:ok, mirrored_id} = FrontDesk.article(article.id, community: destination)
    assert Map.drop(mirrored_id, [:community]) == Map.drop(mirrored_path, [:community])
    assert mirrored_id.community.id == destination.id

    {:ok, unbound} = mock_community(author)
    assert {:error, _} = FrontDesk.article(article.id, community: unbound)
    assert {:error, _} = FrontDesk.article(article.id)
    assert {:error, _} = FrontDesk.article("not-a-uuid", community: community)

    assert {:ok, admin} =
             FrontDesk.article(article.id, author, community: community, mode: :admin)

    assert admin.id == article.id
    assert {:error, _} = FrontDesk.article(article.id, community: community, mode: :admin)
    {:ok, stranger} = db_insert(:user)

    assert {:error, _} =
             FrontDesk.article(article.id, stranger, community: community, mode: :admin)

    assert {:ok, admin_identity} =
             FrontDesk.article(article.id, author,
               community: community,
               mode: :admin,
               view: :identity
             )

    assert admin_identity.id == article.id
    assert {:ok, admin_lite} = FrontDesk.article_lite(path, author, mode: :admin)
    assert admin_lite.id == article.id

    Repo.insert!(%CMS.Model.ArticleReviewBlock{
      article_id: article.id,
      type: :human_review_hold,
      source: :request,
      source_ref: Ecto.UUID.generate(),
      applied_at: DateTime.utc_now(:second)
    })

    assert {:error, _} = FrontDesk.article(path)
    assert {:error, _} = FrontDesk.article(article.id, community: community)
    assert {:error, _} = FrontDesk.article(article.id, community: community, view: :identity)
  end

  test "Article identity and Lite keep separate field contracts" do
    {community, article, _, _} = mock_article(:post)

    path = %{
      community: community.slug,
      thread: :post,
      inner_id: article_inner_id(article, community)
    }

    {result, queries} = capture_queries(fn -> FrontDesk.article(path, view: :identity) end)
    assert {:ok, identity} = result
    assert identity.id == article.id
    assert identity.inner_id == path.inner_id
    assert identity.thread == :post
    assert identity.community.id == community.id
    assert identity.body == nil
    assert identity.title == nil
    refute Ecto.assoc_loaded?(identity.author)
    assert length(queries) == 2

    refute Enum.any?(queries, fn {_, sql} ->
             String.contains?(sql, [~s("users"), ~s("community_tags")])
           end)

    {id_result, id_queries} =
      capture_queries(fn ->
        FrontDesk.article(article.id, community: community, view: :identity)
      end)

    assert {:ok, id_identity} = id_result
    assert Map.drop(id_identity, [:community]) == Map.drop(identity, [:community])
    assert length(id_queries) == 1

    refute Enum.any?(id_queries, fn {_, sql} ->
             String.contains?(sql, [~s("users"), ~s("community_tags")])
           end)

    assert {:ok, lite} = FrontDesk.article_lite(path)

    assert {:ok, page} =
             CMS.Articles.Pagination.page(
               :post,
               %{community: community.slug},
               %GroupherServer.Pagi.Params.Offset{
                 page: 1,
                 size: 20,
                 config_revision: 0
               }
             )

    entry = Enum.find(page.entries, &(&1.id == article.id))
    assert lite == entry
    assert lite.body == nil
    assert lite.title != nil

    binding =
      Repo.get_by!(CMS.Model.ArticleBinding, article_id: article.id, community_id: community.id)

    Repo.insert!(%CMS.Model.PinnedArticle{
      community_id: community.id,
      thread: :post,
      article_binding_id: binding.id
    })

    assert {:ok, %{is_pinned: true}} = FrontDesk.article_lite(path)
    assert {:error, _} = FrontDesk.article(path, view: :unknown)
    assert {:error, _} = FrontDesk.article(path, mode: :unknown, view: :identity)
    assert {:error, _} = FrontDesk.article_lite(path, mode: :internal)

    assert {:ok, internal} =
             FrontDesk.article(article.id,
               mode: :internal,
               view: :identity,
               preload: [author: :user]
             )

    refute Ecto.assoc_loaded?(internal.author)
  end

  test "Doc UUID reads retain the published tree visibility contract" do
    {community, article, _, _} = mock_article(:doc)

    path = %{
      community: community.slug,
      thread: :doc,
      inner_id: article_inner_id(article, community)
    }

    assert {:ok, detail} = FrontDesk.article(path)
    assert {:ok, same} = FrontDesk.article(article.id, community: community)
    assert Map.drop(same, [:community]) == Map.drop(detail, [:community])
    assert same.community.id == detail.community.id
    assert {:ok, identity} = FrontDesk.article(article.id, community: community, view: :identity)
    assert identity.thread == :doc
    assert identity.body == nil
  end

  test "combined Comment identity preserves parent and Comment read errors" do
    {community, post, _, author} = mock_article(:post)

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        article_inner_id(post, community),
        mock_comment("Combined identity errors"),
        author,
        Ecto.UUID.generate()
      )

    {:ok, viewer} = db_insert(:user)

    path = %{
      article: %{
        community: community.slug,
        thread: :post,
        inner_id: article_inner_id(post, community)
      },
      inner_id: comment.inner_id
    }

    for invalid <- [%{path | inner_id: 999_999}, put_in(path, [:article, :inner_id], 999_999)] do
      assert {:error, reason} = CMS.FrontDesk.comment(invalid, viewer)
      assert {:error, ^reason} = CMS.FrontDesk.comment(invalid, viewer, view: :identity)
    end

    Repo.insert!(%CMS.Model.CommentReviewBlock{
      comment_id: comment.id,
      type: :human_review_hold,
      source: :request,
      source_ref: Ecto.UUID.generate(),
      applied_at: DateTime.utc_now(:second)
    })

    assert {:error, reason} = CMS.FrontDesk.comment(path, viewer)
    assert {:error, ^reason} = CMS.FrontDesk.comment(path, viewer, view: :identity)
  end

  defp capture_queries(fun) do
    owner = self()
    ref = make_ref()
    event = Repo.config()[:telemetry_prefix] ++ [:query]

    :ok =
      :telemetry.attach(
        ref,
        event,
        fn _event, _measurements, metadata, {owner, ref} ->
          if self() == owner or owner in Process.get(:"$callers", []) do
            send(owner, {ref, metadata.source, metadata.query})
          end
        end,
        {owner, ref}
      )

    try do
      {fun.(), drain_queries(ref, [])}
    after
      :telemetry.detach(ref)
    end
  end

  defp drain_queries(ref, queries) do
    receive do
      {^ref, source, sql} -> drain_queries(ref, [{source, sql} | queries])
    after
      0 -> queries
    end
  end
end
