Code.require_file("../../../../support/binding_match_facts.exs", __DIR__)

defmodule GroupherServer.Test.Subs.TopicMatchingTest do
  @moduledoc """
  话题前置联验。真实标签变化、成员证明和公开 Post 直接匹配均在隔离事务中执行。
  """

  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.{CMS, Performance, Search, Subs, Test}
  alias CMS.Communities.MembershipProof
  alias CMS.Model.{ArticlePublic, BindingInstance}
  alias Performance.SqlCapture
  alias Test.BindingMatchFacts

  setup do
    for key <- [:isolated_membership_proof, :subs_community_commands] do
      original = Application.fetch_env(:groupher_server, key)
      Application.put_env(:groupher_server, key, true)

      on_exit(fn ->
        case original do
          {:ok, value} -> Application.put_env(:groupher_server, key, value)
          :error -> Application.delete_env(:groupher_server, key)
        end
      end)
    end

    {site, article, _, owner} = mock_article(:post)
    {:ok, reader} = db_insert(:user)

    assert {:ok, tag} =
             CMS.Communities.create_tag(
               site,
               :post,
               mock_attrs(:community_tag),
               owner,
               Ecto.UUID.generate()
             )

    ctx = %Search.Ctx{
      registry: %{},
      entry: :match,
      purpose: :subscription_match,
      actor: reader.id,
      communities: [site.ref],
      anchor: ~U[2026-12-27 12:00:00Z]
    }

    %{site: site, article: article, owner: owner, reader: reader, ctx: ctx, tag: tag}
  end

  test "同目标多条件按候选键独立返回，跨页固定上界且复用键不串目标", f do
    {_, second, _, _} = mock_article(:post, f.site, f.owner)
    {_, third, _, _} = mock_article(:post, f.site, f.owner)
    targets = Enum.map([f.article, second, third], &target(f.site, &1))
    [first, middle, last] = targets

    for {post, resource} <- [{f.article, first}, {second, middle}, {third, last}] do
      assert {:ok, 1} =
               BindingMatchFacts.record(resource, "baseline", Ecto.UUID.generate(), 0, fn ->
                 {:ok, post}
               end)
    end

    for {post, resource} <- [{f.article, first}, {third, last}] do
      assert {:ok, 2} = assign(f, post, resource, :set)
    end

    upper = last.scope_ref
    assert [^first, ^middle] = first_page = page(f.site.ref, 0, upper)
    {_, late, _, _} = mock_article(:post, f.site, f.owner)
    assert target(f.site, late).scope_ref > upper
    assert [^last] = second_page = page(f.site.ref, middle.scope_ref, upper)
    assert [] = page(f.site.ref, upper, upper)

    conditions = candidates(f.tag.slug)

    for resource <- first_page ++ second_page do
      {{:ok, results}, capture} =
        SqlCapture.capture(resource.article_id, "S4 同目标多条件", fn ->
          Search.batch_match(resource, conditions, f.ctx)
        end)

      assert [%{verb: "SELECT", source: "articles"}] = capture.queries
      assert {:ok, ^results} = Search.batch_match(resource, Enum.reverse(conditions), f.ctx)
      expected = if resource == middle, do: :not_matched, else: :matched
      assert {:ok, {^expected, tag_proof}} = results["tag"]
      assert {:ok, {:matched, state_proof}} = results["state"]
      assert {:ok, {:not_matched, _}} = results["negative"]
      assert tag_proof.condition_digest != state_proof.condition_digest
      assert tag_proof.resource_key == {:article, :post, resource.article_id, resource.scope_ref}
      assert tag_proof.recipient_id == f.reader.id
      assert tag_proof.snapshot_id == resource.snapshot_id
      IO.inspect(SqlCapture.counts(capture.queries)["query-us"], label: "S4 匹配微秒")
    end
  end

  test "标签设撤再设与成员退出重入、订阅撤销重选分别核验原发生", f do
    resource = target(f.site, f.article)
    user = f.reader.id

    assert {:ok, _} =
             Repo.transact_result(fn -> MembershipProof.open_in_transaction(f.site, f.owner) end)

    assert {:ok, first} = membership(f, 0, {:grant, user})
    selection = %{action: :select, subscription_id: 0, revision: 0}

    assert {:ok, %{current: old}} =
             Subs.update_community(f.site, f.reader, Ecto.UUID.generate(), selection)

    assert {:ok, 1} =
             BindingMatchFacts.record(resource, "baseline", Ecto.UUID.generate(), 0, fn ->
               {:ok, f.article}
             end)

    assert {:ok, original} = assign_occurrence(f, resource, 1)
    assert original.revision == 2
    assert {:ok, %{^user => %{status: :eligible}}} = verify(f, original.operation_ref, first.id)

    assert {:ok, %{"tag" => {:ok, {:matched, initial}}}} =
             Search.batch_match(resource, candidates(f.tag.slug), f.ctx)

    assert {:ok, 3} = assign(f, f.article, resource, :unset)

    assert {:ok, %{"tag" => {:ok, {:not_matched, _}}}} =
             Search.batch_match(resource, candidates(f.tag.slug), f.ctx)

    assert {:ok, _} = membership(f, 2, {:revoke, user, first.id})
    cancel = %{action: :cancel, subscription_id: old.subscription_id, revision: old.revision}

    assert {:ok, %{current: nil}} =
             Subs.update_community(f.site, f.reader, Ecto.UUID.generate(), cancel)

    assert {:ok, nil} = Subs.current_community(f.site, f.reader)
    assert {:ok, %{^user => %{status: :terminated}}} = verify(f, original.operation_ref, first.id)
    assert {:ok, second} = membership(f, 3, {:grant, user})
    assert second.id != first.id

    assert {:ok, %{current: renewed}} =
             Subs.update_community(f.site, f.reader, Ecto.UUID.generate(), selection)

    assert renewed.condition_id != old.condition_id
    assert renewed.condition_start > old.condition_start

    assert {:ok, latest} = assign_occurrence(f, resource, 4)
    assert latest.revision == 4
    assert latest.operation_ref != original.operation_ref
    assert {:ok, ^renewed} = Subs.current_community(f.site, f.reader)

    assert {:ok, %{"tag" => {:ok, {:matched, ^initial}}}} =
             Search.batch_match(resource, candidates(f.tag.slug), f.ctx)

    assert {:ok, %{^user => %{status: :terminated}}} = verify(f, original.operation_ref, first.id)

    assert {:ok, %{^user => %{status: :unverified}}} =
             verify(f, original.operation_ref, second.id)

    assert {:ok, %{^user => %{status: :eligible}}} = verify(f, latest.operation_ref, second.id)

    history =
      Repo.all(
        from(row in CMS.Model.BindingMatchFact,
          where: row.instance_id == ^resource.scope_ref,
          order_by: [asc: row.revision]
        )
      )

    assert {:ok, ^history} = BindingMatchFacts.interval(history, 1, 4, :isolated)
    assert [[], [_], [], [_]] = Enum.map(history, & &1.tags)

    assert {:pending, :coverage_unverified} =
             BindingMatchFacts.interval(history, 1, 4, :unverified)
  end

  test "成员发生边界失效时标签及历史一并回滚", f do
    resource = target(f.site, f.article)

    assert {:ok, _} =
             Repo.transact_result(fn -> MembershipProof.open_in_transaction(f.site, f.owner) end)

    assert {:ok, _} = membership(f, 0, {:grant, f.reader.id})

    assert {:ok, 1} =
             BindingMatchFacts.record(resource, "baseline", Ecto.UUID.generate(), 0, fn ->
               {:ok, f.article}
             end)

    assert {:error, :membership_boundary_conflict} = assign_occurrence(f, resource, 0)

    refute Repo.exists?(
             from(row in CMS.Model.BindingMatchFact,
               where: row.instance_id == ^resource.scope_ref and row.revision > 1
             )
           )

    assert {:ok, %{"tag" => {:ok, {:not_matched, _}}}} =
             Search.batch_match(resource, candidates(f.tag.slug), f.ctx)
  end

  defp assign_occurrence(f, resource, boundary) do
    Repo.transact_result(fn ->
      with {:ok, revision} <- assign(f, f.article, resource, :set),
           fact =
             Repo.get_by!(CMS.Model.BindingMatchFact,
               instance_id: resource.scope_ref,
               revision: revision
             ),
           {:ok, _} <- membership(f, boundary, {:occurrence, fact.operation_ref}) do
        {:ok, fact}
      end
    end)
  end

  defp target(site, article) do
    instance = Repo.get_by!(BindingInstance, article_id: article.id, community_id: site.id)

    %{
      type: :article,
      thread: :post,
      article_id: article.id,
      scope_ref: instance.id,
      community_ref: site.ref,
      snapshot_id: Repo.get!(ArticlePublic, article.id).snapshot_id
    }
  end

  defp page(ref, cursor, upper) do
    {rows, capture} =
      SqlCapture.capture(ref, "S4 目标分页", fn ->
        Repo.all(
          from(i in BindingInstance,
            join: p in ArticlePublic,
            on: p.article_id == i.article_id,
            join: a in CMS.Model.Article,
            on: a.id == i.article_id and a.thread == :post,
            where:
              i.community_ref == ^ref and is_nil(i.closed_at) and i.id > ^cursor and
                i.id <= ^upper,
            order_by: [asc: i.id],
            limit: 2,
            select: %{
              type: :article,
              thread: :post,
              article_id: i.article_id,
              scope_ref: i.id,
              community_ref: i.community_ref,
              snapshot_id: p.snapshot_id
            }
          )
        )
      end)

    assert [%{verb: "SELECT", source: "binding_instances"}] = capture.queries
    IO.inspect(SqlCapture.counts(capture.queries)["query-us"], label: "S4 分页微秒")
    rows
  end

  defp assign(f, post, resource, action) do
    BindingMatchFacts.record(resource, "tags", Ecto.UUID.generate(), 0, fn ->
      case action do
        :set -> CMS.Communities.set_tag(post, f.tag.id, f.owner, Ecto.UUID.generate())
        :unset -> CMS.Communities.unset_tag(post, f.tag.id, f.owner, Ecto.UUID.generate())
      end
    end)
  end

  defp candidates(slug) do
    for {key, field, value} <- [
          {"tag", "tag", slug},
          {"state", "state", "published"},
          {"negative", "state", "archived"}
        ] do
      filter = %{
        "and" => [
          %{"field" => "type", "op" => "eq", "value" => "article"},
          %{"field" => "thread", "op" => "eq", "value" => "post"},
          %{"field" => field, "op" => "eq", "value" => value}
        ]
      }

      %{
        key: key,
        query: %{"version" => 1, "sources" => [%{"resource" => "artiment", "filter" => filter}]}
      }
    end
  end

  defp membership(f, boundary, action) do
    Repo.transact_result(fn ->
      MembershipProof.change_in_transaction(
        f.site,
        f.owner,
        {Ecto.UUID.generate(), Ecto.UUID.generate()},
        boundary,
        action
      )
    end)
  end

  defp verify(f, occurrence, membership_id) do
    Repo.transact_result(fn ->
      CMS.verify_isolated_memberships(f.site, occurrence, %{f.reader.id => membership_id})
    end)
  end
end
