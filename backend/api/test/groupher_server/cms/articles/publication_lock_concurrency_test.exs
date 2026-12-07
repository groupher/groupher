defmodule GroupherServer.Test.CMS.Articles.PublicationLockConcurrencyTest do
  @moduledoc false
  use ExUnit.Case, async: false
  import Ecto.Query
  import GroupherServer.Support.Factory

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{Article, ArticleEvent, ArticlePublic, ArticleSnapshot, ArticleWorkingCopy}

  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"

  test "two different publications with the same expected head preserve one public pointer and the edit chain" do
    Sandbox.unboxed_run(Repo, fn ->
      {community, post, _attrs, actor} = mock_article(:post)

      try do
        article = Repo.get!(Article, post.id)
        work = Repo.get_by!(ArticleWorkingCopy, article_id: article.id, scope_type: :default)
        original = Repo.get!(ArticlePublic, article.id)
        initial_events = events(article.id)
        previous = Enum.find(Enum.reverse(initial_events), &(&1.type != :publish))

        save = fn title, revision ->
          assert {:ok, edited} =
                   CMS.Articles.save_working_copy(
                     article,
                     community,
                     work.id,
                     %{title: title},
                     revision,
                     actor,
                     Ecto.UUID.generate()
                   )

          edited.revision
        end

        first_revision = save.("first candidate", work.revision)
        second_revision = save.("second candidate", first_revision)
        assert Repo.get!(ArticlePublic, article.id).snapshot_id == original.snapshot_id
        [first, second] = Enum.drop(events(article.id), length(initial_events))
        assert first.type == :edit and second.type == :edit
        assert first.previous_event_id == previous.id and second.previous_event_id == first.id
        assert first.before_revision == work.revision and first.after_revision == first_revision

        assert second.before_revision == first_revision and
                 second.after_revision == second_revision

        assert first.before_snapshot_id == original.snapshot_id
        assert second.before_snapshot_id == first.after_snapshot_id
        assert Repo.get!(ArticleSnapshot, first.after_snapshot_id).title == "first candidate"
        assert Repo.get!(ArticleSnapshot, second.after_snapshot_id).title == "second candidate"

        parent = self()

        # Hold the actual expected head so both independent commands contend before either commits.
        {tasks, pids} =
          Repo.transaction(fn ->
            Repo.one!(
              from(p in ArticlePublic, where: p.article_id == ^article.id, lock: "FOR UPDATE")
            )

            holder = backend_pid()

            tasks =
              for snapshot <- [first.after_snapshot_id, second.after_snapshot_id] do
                Task.async(fn ->
                  Sandbox.unboxed_run(Repo, fn ->
                    Repo.checkout(fn ->
                      send(parent, {:publishing, backend_pid()})

                      CMS.Articles.publish_article(
                        article,
                        community,
                        %{snapshot_id: snapshot},
                        original.snapshot_id,
                        actor,
                        Ecto.UUID.generate()
                      )
                    end)
                  end)
                end)
              end

            pids =
              for _task <- tasks do
                assert_receive {:publishing, pid}, 5_000
                pid
              end

            assert Enum.any?(1..150, fn _ ->
                     waiting =
                       Repo.all(
                         from(a in "pg_stat_activity",
                           where: a.pid in ^pids,
                           select: fragment("pg_blocking_pids(?)", a.pid)
                         )
                       )

                     if length(waiting) == 2 and Enum.all?(waiting, &(&1 != [])) and
                          holder in List.flatten(waiting) do
                       true
                     else
                       Process.sleep(10)
                       false
                     end
                   end)

            {tasks, pids}
          end)
          |> elem(1)

        refute hd(pids) == List.last(pids)
        results = Task.await_many(tasks, 15_000)
        assert [{:ok, %{public: selected}}] = Enum.filter(results, &match?({:ok, _}, &1))
        assert {:error, :public_conflict} in results
        assert selected.snapshot_id in [first.after_snapshot_id, second.after_snapshot_id]
        assert Repo.get!(ArticlePublic, article.id).snapshot_id == selected.snapshot_id
        final_events = events(article.id)
        assert [publish] = Enum.drop(final_events, length(initial_events) + 2)
        assert publish.type == :publish
        assert publish.before_snapshot_id == original.snapshot_id
        assert publish.after_snapshot_id == selected.snapshot_id
        assert is_nil(publish.previous_event_id)
        assert Enum.map(final_events, & &1.sequence) == Enum.to_list(1..length(final_events))
      after
        assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(community.slug)
      end
    end)
  end

  defp events(article_id) do
    Repo.all(from(e in ArticleEvent, where: e.article_id == ^article_id, order_by: e.sequence))
  end

  defp backend_pid do
    Repo.one!(
      from(a in "pg_stat_activity", where: a.pid == fragment("pg_backend_pid()"), select: a.pid)
    )
  end
end
