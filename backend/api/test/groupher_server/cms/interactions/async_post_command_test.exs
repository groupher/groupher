defmodule GroupherServer.Test.CMS.Interactions.AsyncPostCommandTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.{CMS, Repo}
  alias CMS.Interactions.Model.InteractionEvent
  alias CMS.Model.ArticleUpvote

  test "Post 有效变化原子登记源事件，重放和无变化不增加事件" do
    {community, post, _, actor} = mock_article(:post)
    add_id = Ecto.UUID.generate()

    {result, statements} = capture_queries(fn -> CMS.Interactions.upvote(post, actor, add_id) end)
    assert {:ok, %{reaction_outcome: :changed}} = result
    assert Enum.count(statements, &(&1 =~ "INSERT INTO" and &1 =~ "interaction_events")) == 1

    refute Enum.any?(statements, fn sql ->
             sql =~ "INSERT INTO" and (sql =~ "analysis_metric_events" or sql =~ "outbox_events")
           end)

    refute Enum.any?(statements, fn sql ->
             (sql =~ "INSERT INTO" or sql =~ "UPDATE") and sql =~ "post_reaction_infos"
           end)

    fact = Repo.get_by!(ArticleUpvote, article_id: post.id, user_id: actor.id)
    assert [added] = events(post.id)
    assert added.action == :add
    assert added.fact_ref == "article_upvote/#{fact.id}"
    assert added.identity_ref == actor.id
    assert added.community_ref == community.id
    assert is_integer(added.binding_ref)
    assert is_integer(added.author_user_ref)
    assert added.wakeup_pending

    assert {:ok, %{reaction_outcome: :changed}} = CMS.Interactions.upvote(post, actor, add_id)

    assert {:ok, %{reaction_outcome: :unchanged}} =
             CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())

    assert [^added] = events(post.id)

    remove_id = Ecto.UUID.generate()

    assert {:ok, %{reaction_outcome: :changed}} =
             CMS.Interactions.undo_upvote(post, actor, remove_id)

    refute Repo.exists?(from(f in ArticleUpvote, where: f.id == ^fact.id))

    assert {:ok, %{reaction_outcome: :changed}} =
             CMS.Interactions.undo_upvote(post, actor, remove_id)

    assert {:ok, %{reaction_outcome: :unchanged}} =
             CMS.Interactions.undo_upvote(post, actor, Ecto.UUID.generate())

    assert [addition, removal] = Enum.sort_by(events(post.id), & &1.action)
    assert addition.id == added.id
    assert removal.action == :remove
    assert removal.fact_ref == added.fact_ref
    assert removal.operation_ref != added.operation_ref
  end

  test "已确认命令可在写保护期间恢复，新命令不留 Fact 或事件" do
    {_community, post, _, actor} = mock_article(:post)
    add_id = Ecto.UUID.generate()
    remove_id = Ecto.UUID.generate()
    assert {:ok, %{reaction_outcome: :changed}} = CMS.Interactions.upvote(post, actor, add_id)

    Application.put_env(:groupher_server, :interaction_write_protected, true)
    on_exit(fn -> Application.delete_env(:groupher_server, :interaction_write_protected) end)

    assert {:ok, %{reaction_outcome: :changed}} = CMS.Interactions.upvote(post, actor, add_id)
    assert {:error, _} = CMS.Interactions.undo_upvote(post, actor, remove_id)
    assert [_] = events(post.id)

    assert Repo.exists?(
             from(f in ArticleUpvote, where: f.article_id == ^post.id and f.user_id == ^actor.id)
           )

    Application.delete_env(:groupher_server, :interaction_write_protected)

    assert {:ok, %{reaction_outcome: :changed}} =
             CMS.Interactions.undo_upvote(post, actor, remove_id)

    assert length(events(post.id)) == 2
  end

  test "错误绑定不能提交 Fact 或可靠事件" do
    {_community, post, _, actor} = mock_article(:post)
    unbound = %{post | community: %CMS.Model.Community{id: -1}}
    assert {:error, _} = CMS.Interactions.upvote(unbound, actor, Ecto.UUID.generate())
    assert events(post.id) == []

    refute Repo.exists?(
             from(f in ArticleUpvote, where: f.article_id == ^post.id and f.user_id == ^actor.id)
           )
  end

  test "外层事务回滚 Fact、Receipt 与事件后，同一命令可以重新执行" do
    {_community, post, _, actor} = mock_article(:post)
    command_id = Ecto.UUID.generate()

    assert {:error, :forced_rollback} =
             Repo.transact_result(fn ->
               assert {:ok, %{reaction_outcome: :changed}} =
                        CMS.Interactions.upvote(post, actor, command_id)

               assert [_] = events(post.id)
               {:error, :forced_rollback}
             end)

    assert events(post.id) == []

    refute Repo.exists?(
             from(f in ArticleUpvote, where: f.article_id == ^post.id and f.user_id == ^actor.id)
           )

    assert {:ok, %{reaction_outcome: :changed}} = CMS.Interactions.upvote(post, actor, command_id)
    assert [_] = events(post.id)
  end

  defp events(article_id) do
    Repo.all(from(event in InteractionEvent, where: event.stable_target_ref == ^article_id))
  end

  defp capture_queries(operation) do
    ref = make_ref()
    handler = {__MODULE__, ref}
    event = Keyword.fetch!(Repo.config(), :telemetry_prefix) ++ [:query]

    :ok =
      :telemetry.attach(
        handler,
        event,
        fn _, _, metadata, {pid, reference} ->
          if self() == pid do
            send(pid, {reference, metadata.query})
          end
        end,
        {self(), ref}
      )

    try do
      result = operation.()
      {result, collect(ref, [])}
    after
      :telemetry.detach(handler)
    end
  end

  defp collect(ref, queries) do
    receive do
      {^ref, query} -> collect(ref, [query | queries])
    after
      0 -> Enum.reverse(queries)
    end
  end
end
