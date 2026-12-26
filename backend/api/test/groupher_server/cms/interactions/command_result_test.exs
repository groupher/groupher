defmodule GroupherServer.Test.CMS.Interactions.CommandResultTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.ArticleStats

  test "Article reaction result fails when the public stats projection is unavailable" do
    {_community, post, _attrs, user} = mock_article(:post)

    raw_result = CMS.Interactions.upvote(post, user, Ecto.UUID.generate())
    Repo.delete_all(ArticleStats)

    assert {:error, _reason} = CMS.Interactions.CommandResult.build(raw_result, user)
  end

  test "Article interaction responses preserve cold participant snapshots without enqueueing profile jobs" do
    {community, post, _attrs, user} = mock_article(:post)

    assert {:ok, _} =
             CMS.Comments.create_comment_payload(
               :post,
               post,
               mock_comment(),
               user,
               Ecto.UUID.generate()
             )

    raw_result = CMS.Interactions.upvote(post, user, Ecto.UUID.generate())
    Helper.Cache.clear(:snapshot)
    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})
    env = Application.fetch_env!(:groupher_server, :env)
    Application.put_env(:groupher_server, :env, :dev)
    on_exit(fn -> Application.put_env(:groupher_server, :env, env) end)

    worker = Oban.Worker.to_string(GroupherServer.Jobs.SnapshotRefresh)
    jobs = from(j in Oban.Job, where: j.worker == ^worker)
    before = Repo.aggregate(jobs, :count)

    assert {:ok, %{article_stats: %{comments_participants: participants}}} =
             CMS.Interactions.CommandResult.build(raw_result, user)

    assert Enum.any?(participants, &(&1.id == user.id))
    assert Repo.aggregate(jobs, :count) == before

    assert is_map(CMS.ArticleStats.for_public_articles(:post, [post], community.slug))
    assert Repo.aggregate(jobs, :count) == before + 1
  end

  test "Article reaction result reads the current binding and Community slug" do
    {community, post, _attrs, user} = mock_article(:post)
    {:ok, mirror} = mock_community(user)

    {:ok, binding} =
      Repo.transact(fn ->
        CMS.Articles.BindingPersist.mirror(post, mirror, Ecto.UUID.generate())
      end)

    command_id = Ecto.UUID.generate()
    raw = CMS.Interactions.upvote(%{post | community: mirror}, user, command_id)

    assert {:ok, %{article_stats: %{inner_id: inner_id}}} =
             CMS.Interactions.CommandResult.build(raw, user)

    assert inner_id == binding.inner_id

    assert {:ok, :done} =
             Repo.transact(fn ->
               CMS.Articles.BindingPersist.unmirror(post, mirror, Ecto.UUID.generate())
             end)

    assert {:error, %{reason: :binding_not_found}} =
             CMS.Interactions.CommandResult.build(raw, user)

    {:ok, new_binding} =
      Repo.transact(fn ->
        CMS.Articles.BindingPersist.mirror(post, mirror, Ecto.UUID.generate())
      end)

    assert {:ok, renamed} =
             CMS.Communities.update(
               mirror,
               %{slug: "s1-" <> String.slice(Ecto.UUID.generate(), 0, 8)},
               user,
               Ecto.UUID.generate()
             )

    assert {:ok,
            %{
              article_stats: %{community: slug, inner_id: current_id},
              interaction_state: %{community: slug}
            }} = CMS.Interactions.CommandResult.build(raw, user)

    assert slug == renamed.slug
    assert current_id == new_binding.inner_id
    assert community.id != renamed.id
  end

  test "Comment command result fails when the public stats projection is unavailable" do
    {_community, post, _attrs, user} = mock_article(:post)

    raw_result =
      CMS.Comments.create_comment_payload(
        :post,
        post,
        mock_comment(),
        user,
        Ecto.UUID.generate()
      )

    assert {:ok, %{article_stats: %{article_id: _}}} =
             CMS.Comments.CommandResult.build(raw_result)

    Repo.delete_all(ArticleStats)

    assert {:error, _reason} = CMS.Comments.CommandResult.build(raw_result)
  end
end
