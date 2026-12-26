defmodule GroupherServer.Test.CMS.Gate.PostCommentTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, CommandPipeline}
  alias CMS.Articles.{BindingPersist, BindingTrashPersist}
  alias CMS.Gate.Context.Access.PostComment
  alias CMS.Model.{Article, ArticleBinding, ArticleLifecycle, CommunityLifecycle, PostState}

  test "admission resolves canonical Post and binding fields and follows entry visibility" do
    {a, public, _, author} = mock_article(:post)
    {:ok, b} = mock_community(author)
    {:ok, actor} = db_insert(:user)
    post = Repo.get!(Article, public.id)

    assert {:ok, b_binding} =
             Repo.transact(fn -> BindingPersist.mirror(post, b, Ecto.UUID.generate()) end)

    a_binding = Repo.get_by!(ArticleBinding, article_id: public.id, community_id: a.id)
    Repo.update_all(from(s in PostState, where: s.article_id == ^post.id), set: [cat: :qa])

    assert {:ok, %PostComment{article: admitted, binding: binding, question?: true}} =
             check(actor, public.id, b)

    assert binding.id == b_binding.id
    assert binding.inner_id == b_binding.inner_id
    assert admitted.author.user.id == author.id
    assert admitted.community.id == b.id

    assert {:ok, _} = Repo.transact(fn -> BindingTrashPersist.hide(post, b, author) end)
    assert {:error, %{reason: :permission_denied}} = check(author, public.id, b)
    assert {:ok, %PostComment{binding: %{id: a_id}}} = check(actor, public.id, a)
    assert a_id == a_binding.id

    Repo.update_all(from(p in Article, where: p.id == ^public.id), set: [comments_locked: true])
    assert {:error, %{reason: :article_comments_locked}} = check(actor, public.id, a)

    Repo.update_all(from(p in ArticleLifecycle, where: p.article_id == ^public.id),
      set: [state: :archived]
    )

    assert {:error, %{reason: :ancestor_article_archived}} = check(actor, public.id, a)

    Repo.update_all(from(c in CommunityLifecycle, where: c.community_id == ^a.id),
      set: [state: :read_only]
    )

    assert {:error, %{reason: :ancestor_community_not_writable}} = check(actor, public.id, a)
  end

  test "ordinary Post admission reads its canonical facts once and skips Passport" do
    {community, post, _, _author} = mock_article(:post)
    {:ok, actor} = db_insert(:user)
    id = make_ref()
    :ok = :telemetry.attach(id, [:groupher_server, :repo, :query], &__MODULE__.capture/4, self())

    try do
      assert {:ok, %PostComment{}} = check(actor, post.id, community)
    after
      :telemetry.detach(id)
    end

    queries =
      Stream.repeatedly(fn ->
        receive do
          {:admission_query, query} -> query
        after
          0 -> nil
        end
      end)
      |> Enum.take_while(& &1)

    assert Enum.count(queries, &String.contains?(&1, ~s("article_bindings"))) == 1
    refute Enum.any?(queries, &String.contains?(&1, ~s("global_passports")))
    refute Enum.any?(queries, &String.contains?(&1, ~s("community_admins")))
    refute Enum.any?(queries, &String.contains?(&1, ~s("article_co_authors")))
  end

  @doc false
  def capture(_name, _timings, %{query: q}, owner) when owner == self() do
    send(owner, {:admission_query, q})
  end

  def capture(_, _, _, _), do: :ok

  test "platform review permits the Post owner and a reviewer with original scope" do
    {community, public, _, owner} = mock_article(:post)
    {:ok, viewer} = db_insert(:user)
    {:ok, reviewer} = db_insert(:user)
    lifecycle = Repo.get_by!(ArticleLifecycle, article_id: public.id)

    assert {:ok, _} =
             Repo.transact(fn ->
               CMS.Review.Restrictions.apply(lifecycle, %{
                 operation_ref: Ecto.UUID.generate(),
                 scope_key: "platform",
                 type: :report_threshold_hold,
                 source: :domain,
                 source_ref: "post-comment-admission",
                 applied_at: DateTime.utc_now(:second)
               })
             end)

    assert {:ok, _} =
             Repo.transact(fn ->
               GroupherServer.Passport.grant_global_in_transaction(reviewer.id, nil, %{
                 GroupherServer.Passport.GateAction.review_platform_read() => true
               })
             end)

    assert {:error, %{reason: :permission_denied}} = check(viewer, public.id, community)
    assert {:ok, %PostComment{}} = check(owner, public.id, community)
    assert {:ok, %PostComment{}} = check(reviewer, public.id, community)
  end

  defp check(actor, article_id, community) do
    Repo.transact(fn ->
      CommandPipeline.StageContext.run(:gate, fn ->
        CMS.Gate.post_comment(actor, article_id, community)
      end)
    end)
  end
end
