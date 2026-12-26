defmodule GroupherServer.Test.CMS.Articles.PostPublicationsTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import GroupherServer.Support.Factory

  alias GroupherServer.{CMS, Repo, Subs}
  alias CMS.Articles.{BindingPersist, BindingTrashPersist, MutationLock, PostPublications}
  alias CMS.Model.{Article, ArticleBinding, ArticleEvent, PostPublication}
  alias GroupherServer.Support.Factory.Articles, as: ArticleFixtures
  alias Subs.Model.RuleDomain

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
  end

  test "真实首发固定原发生；批量复核只执行一条 SQL" do
    assert {:ok, :verified} =
             Repo.transact_result(fn ->
               {community, post, _, _} = mock_article(:post)
               {other, second_post, _, _} = mock_article(:post)
               {binding, event} = origin(community, post)
               {second_binding, second_event} = origin(other, second_post)

               assert {:error, :unverified_publication_selection} =
                        PostPublications.record_in_transaction(binding, Ecto.UUID.generate(), %{})

               assert {:error, :unverified_publication_selection} =
                        PostPublications.record_in_transaction(
                          binding,
                          second_event.operation_ref,
                          %{}
                        )

               {{:ok, first}, queries} =
                 collect_sql(fn ->
                   PostPublications.record_in_transaction(binding, event.operation_ref, %{})
                 end)

               assert Enum.count(queries, fn {sql, _} ->
                        sql =~ ~s(INSERT INTO "cms"."post_publications")
                      end) == 1

               report_sql("record", queries)

               assert {:ok, second} =
                        PostPublications.record_in_transaction(
                          second_binding,
                          second_event.operation_ref,
                          %{}
                        )

               {{:ok, ^first}, replay_queries} =
                 collect_sql(fn ->
                   PostPublications.record_in_transaction(binding, event.operation_ref, %{})
                 end)

               refute Enum.any?(replay_queries, fn {sql, _} -> sql =~ "INSERT" end)
               report_sql("replay", replay_queries)

               assert first.selection_ref == event.after_snapshot_id
               assert first.community_ref == community.ref
               assert first.operation_ref == event.operation_ref
               assert is_nil(first.rule_boundary)
               refute first.occurrence_ref == second.occurrence_ref

               missing = Ecto.UUID.generate()

               for ids <- [
                     [first.occurrence_ref],
                     [first.occurrence_ref, second.occurrence_ref, missing]
                   ] do
                 {{:ok, results}, [{sql, _}] = queries} =
                   collect_sql(fn -> PostPublications.verify(ids) end)

                 assert %{status: :public, fact: ^first} = results[first.occurrence_ref]
                 assert map_size(results) == length(ids -- [missing])
                 assert sql =~ ~s("post_publications")
                 assert sql =~ ~s("article_review_blocks")
                 report_sql("verify #{length(ids)} UUIDs", queries)
               end

               {:ok, :verified}
             end)
  end

  test "编辑和恢复保留原选版，回迁不复活已关闭的范围" do
    assert {:ok, :verified} =
             Repo.transact_result(fn ->
               {community, post, _, actor} = mock_article(:post)
               {:ok, destination} = mock_community(actor)
               {binding, event} = origin(community, post)
               article = Repo.get!(Article, post.id)

               assert {:ok, fact} =
                        PostPublications.record_in_transaction(binding, event.operation_ref, %{})

               work = Repo.get_by!(CMS.Model.ArticleWorkingCopy, article_id: article.id)
               body_bag = "更新后的讨论" |> ArticleFixtures.rich_text() |> ArticleFixtures.body_bag()

               assert {:ok, edited} =
                        CMS.Articles.save_working_copy(
                          article,
                          community,
                          work.id,
                          %{body_bag: body_bag},
                          work.revision,
                          actor,
                          Ecto.UUID.generate()
                        )

               assert {:ok, %{public: public}} =
                        CMS.Articles.publish_article(
                          article,
                          community,
                          %{working_copy_id: work.id, revision: edited.revision},
                          fact.selection_ref,
                          actor,
                          Ecto.UUID.generate()
                        )

               refute public.snapshot_id == fact.selection_ref
               assert {:ok, results} = PostPublications.verify([fact.occurrence_ref])

               assert %{fact: ^fact, status: :public, current_selection_ref: current} =
                        results[fact.occurrence_ref]

               assert current == public.snapshot_id

               assert {:ok, %{row: trash}} = BindingTrashPersist.hide(article, community, actor)
               assert_status(fact, :unavailable)
               assert {:ok, _} = BindingTrashPersist.restore(article, community, trash.id, "1")
               assert_status(fact, :public)

               assert {:ok, _} =
                        BindingPersist.move(article, community, destination, Ecto.UUID.generate())

               assert {:ok, _} =
                        BindingPersist.move(article, destination, community, Ecto.UUID.generate())

               assert_status(fact, :terminated)
               {:ok, :verified}
             end)
  end

  test "首发固定真实规则域边界，模块关闭后不再给当前公开证据" do
    assert {:ok, :verified} =
             Repo.transact_result(fn ->
               {:ok, actor} = db_insert(:user)
               {:ok, community} = mock_community(actor)
               assert {:ok, _} = MutationLock.lock_community_plan([], [community.id])

               Repo.insert!(%RuleDomain{
                 community_ref: community.ref,
                 boundary: 7,
                 post_generation: 3,
                 post_enabled_from_boundary: 2
               })

               assert {:ok, domains} = Subs.Query.boundaries([community.ref])
               {_, post, _, _} = mock_article(:post, community, actor)
               {binding, event} = origin(community, post)

               assert {:ok, fact} =
                        PostPublications.record_in_transaction(
                          binding,
                          event.operation_ref,
                          domains
                        )

               assert {fact.rule_boundary, fact.post_generation, fact.post_enabled_from_boundary} ==
                        {7, 3, 2}

               assert_status(fact, :public)

               Repo.get_by!(CMS.Model.CommunityDashboard, community_id: community.id)
               |> CMS.Model.CommunityDashboard.changeset(%{enable: %{post: false}})
               |> Repo.update!()

               assert_status(fact, :unavailable)
               {:ok, :verified}
             end)
  end

  test "来源事务回滚时不会留下 P1" do
    assert {:error, {:forced_failure, id}} =
             Repo.transact_result(fn ->
               {community, post, _, _} = mock_article(:post)
               {binding, event} = origin(community, post)

               assert {:ok, fact} =
                        PostPublications.record_in_transaction(binding, event.operation_ref, %{})

               {:error, {:forced_failure, fact.occurrence_ref}}
             end)

    assert {:ok, %{}} == PostPublications.verify([id])
    assert is_nil(Repo.get(PostPublication, id))
  end

  defp origin(community, post) do
    binding = Repo.get_by!(ArticleBinding, article_id: post.id, community_id: community.id)

    event =
      Repo.one!(
        from(event in ArticleEvent,
          where: event.article_id == ^post.id and event.type == :publish
        )
      )

    {binding, event}
  end

  defp assert_status(fact, status) do
    assert {:ok, results} = PostPublications.verify([fact.occurrence_ref])
    assert %{fact: ^fact, status: ^status} = results[fact.occurrence_ref]
  end

  defp collect_sql(fun) do
    handler = {__MODULE__, make_ref()}
    caller = self()

    :ok =
      :telemetry.attach(
        handler,
        Repo.config()[:telemetry_prefix] ++ [:query],
        fn _, measurements, metadata, _ ->
          if self() == caller do
            send(caller, {handler, metadata.query, measurements.query_time || 0})
          end
        end,
        nil
      )

    try do
      {fun.(), receive_sql(handler)}
    after
      :telemetry.detach(handler)
    end
  end

  defp receive_sql(handler) do
    receive do
      {^handler, sql, query_time} -> [{sql, query_time} | receive_sql(handler)]
    after
      0 -> []
    end
  end

  defp report_sql(label, queries) do
    query_time = queries |> Enum.map(&elem(&1, 1)) |> Enum.sum()
    micros = System.convert_time_unit(query_time, :native, :microsecond)
    IO.puts("P1 #{label}: #{length(queries)} SQL, query_time=#{micros} us")
  end
end
