defmodule GroupherServer.Test.CMS.Communities.SubsPublicationBoundaryTest do
  @moduledoc """
  S1.2 使用独立提交的真实 Post 命令和测试专用规则行。只验证事务边界，
  不替 CMS 登记绑定实例，也不写入订阅候选或消息。
  """
  use ExUnit.Case, async: false

  import Ecto.Query
  import GroupherServer.Support.Factory

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{CMS, Repo}
  alias CMS.Articles.{BindingInstances, MutationLock}
  alias CMS.Gate.Context.Scope.Article, as: ArticleContext
  alias CMS.Model.{Article, ArticleBinding, ArticleEvent, ArticlePublic, CommandReceipt}
  alias CMS.Outbox.Event

  defmodule Fixture do
    @moduledoc "仅在隔离测试库生成独立规则域和捕获表，测试结束后删除。"
    use Ecto.Migration

    def migrate(operation, names) do
      Process.put(__MODULE__, names)

      try do
        Ecto.Migration.Runner.run(
          Repo,
          Repo.config(),
          0,
          __MODULE__,
          :forward,
          operation,
          operation,
          log: false
        )
      after
        Process.delete(__MODULE__)
      end
    end

    def up do
      {rules, captures} = Process.get(__MODULE__)

      create table(rules, primary_key: false) do
        add(:community_ref, :text, primary_key: true)
        add(:revision, :bigint, null: false)
      end

      create table(captures, primary_key: false) do
        add(:operation_ref, :text, primary_key: true)
        add(:community_ref, :text, null: false)
        add(:revision, :bigint, null: false)
      end
    end

    def down do
      {rules, captures} = Process.get(__MODULE__)
      drop_if_exists(table(captures))
      drop_if_exists(table(rules))
    end
  end

  @moduletag :committed
  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"

  setup do
    suffix = Ecto.UUID.generate() |> String.replace("-", "") |> String.slice(0, 16)
    table = "subs_boundary_#{suffix}"
    captures = table <> "_captures"

    Sandbox.unboxed_run(Repo, fn ->
      {:ok, owner} =
        db_insert(:user, login: "owner_#{suffix}", email: "owner_#{suffix}@example.org")

      {:ok, reader} =
        db_insert(:user, login: "reader_#{suffix}", email: "reader_#{suffix}@example.org")

      {:ok, site} = mock_community(owner)
      {:ok, other} = mock_community(reader)

      on_exit(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Fixture.migrate(:down, {table, captures})
          assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(site.slug)
          assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(other.slug)
        end)
      end)

      Fixture.migrate(:up, {table, captures})
      Repo.insert_all(table, [%{community_ref: site.ref, revision: 0}])

      attrs = mock_attrs(:post, %{community_id: site.id, author: %{user: owner}})

      %{
        site: site,
        other: other,
        owner: owner,
        reader: reader,
        table: table,
        captures: captures,
        attrs: attrs,
        command: Ecto.UUID.generate()
      }
    end)
  end

  test "先启动的首发在规则提交后取到新修订，命令重放保留原发布", f do
    assert {{:ok, 1}, {:ok, source}} = race(f, :rule, :commit)
    assert source.revision == 1
    verify_source(f, source)
  end

  test "先启动的规则在首发提交后生效，不能追认旧发布", f do
    assert {{:ok, source}, {:ok, 1}} = race(f, :publish, :commit)
    assert source.revision == 0
    verify_source(f, source)
  end

  test "规则回滚后首发只读到已提交的旧修订", f do
    assert {{:error, {:forced_rollback, 1}}, {:ok, source}} = race(f, :rule, :rollback)
    assert source.revision == 0
    verify_source(f, source, 0)
  end

  test "首发回滚不留下公开事实，规则仍可独立提交", f do
    assert {{:error, {:forced_rollback, source}}, {:ok, 1}} = race(f, :publish, :rollback)

    Sandbox.unboxed_run(Repo, fn ->
      refute Repo.get_by(CommandReceipt, command_id: f.command)
      refute Repo.get(ArticlePublic, source.id)
      refute Repo.get_by(ArticleBinding, article_id: source.id, community_id: f.site.id)
      refute Repo.get_by(ArticleEvent, operation_ref: source.event.operation_ref)
      refute Repo.get_by(Event, operation_ref: source.event.operation_ref)
      refute Repo.get_by(CMS.Model.BindingInstance, article_id: source.id)
      refute Repo.get(CMS.Model.BindingInstance, source.scope)
      refute captured_revision(f, source)
      assert {:ok, post} = publish(f)
      assert Repo.get!(ArticlePublic, post.id)
      refute post.id == source.id
    end)
  end

  test "模块关闭后旧锚点仍可定位，重开不能改写发生时的边界", f do
    assert {{:ok, source}, {:ok, 1}} = race(f, :publish, :commit)

    Sandbox.unboxed_run(Repo, fn ->
      for enabled <- [false, true] do
        assert {:ok, _} =
                 CMS.Dashboard.update_for_operations(
                   f.site,
                   :enable,
                   %{post: enabled},
                   Ecto.UUID.generate()
                 )

        assert readable?(f, source.id, f.site) == enabled
        assert captured_revision(f, source) == 0

        assert Repo.get_by!(ArticleEvent,
                 operation_ref: source.event.operation_ref,
                 type: :publish
               ) == source.event
      end
    end)
  end

  defp race(f, first, outcome) do
    parent = self()
    second = if first == :rule, do: :publish, else: :rule
    waiting = transaction(f, second, parent, :wait, :commit)
    assert_receive {:started, waiter}, 5_000
    holding = transaction(f, first, parent, :hold, outcome)
    assert_receive {:locked, holder}, 5_000
    refute waiter == holder

    try do
      send(waiting.pid, :proceed)
      assert blocked_by?(waiter, holder)
    after
      send(holding.pid, :proceed)
    end

    {Task.await(holding, 10_000), Task.await(waiting, 10_000)}
  end

  defp transaction(f, action, parent, barrier, outcome) do
    Task.async(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.transact_result(fn ->
          assert {:ok, _} = MutationLock.lock_community_plan([], [f.site.id])

          pid =
            Repo.one!(
              from(a in "pg_stat_activity",
                where: a.pid == fragment("pg_backend_pid()"),
                select: a.pid
              )
            )

          if barrier == :wait do
            send(parent, {:started, pid})
            proceed()
          end

          value = apply_change(f, action)

          if barrier == :hold do
            send(parent, {:locked, pid})
            proceed()
          end

          if outcome == :rollback, do: {:error, {:forced_rollback, value}}, else: {:ok, value}
        end)
      end)
    end)
  end

  defp proceed do
    receive do
      :proceed -> :ok
    after
      10_000 -> flunk("未收到事务放行信号")
    end
  end

  defp blocked_by?(waiter, holder) do
    Sandbox.unboxed_run(Repo, fn ->
      Enum.any?(1..80, fn _ ->
        blocked =
          Repo.exists?(
            from(a in "pg_stat_activity",
              where: a.pid == ^waiter and fragment("? = ANY(pg_blocking_pids(?))", ^holder, a.pid)
            )
          )

        if not blocked, do: Process.sleep(15)
        blocked
      end)
    end)
  end

  defp apply_change(f, :rule) do
    query = rule(f)
    revision = Repo.one!(from(r in query, lock: "FOR UPDATE", select: r.revision))
    assert {1, _} = Repo.update_all(query, inc: [revision: 1])
    revision + 1
  end

  defp apply_change(f, :publish) do
    revision = Repo.one!(from(r in rule(f), lock: "FOR SHARE", select: r.revision))
    assert {:ok, post} = publish(f)
    assert readable?(f, post.id, f.site)
    binding = Repo.get_by!(ArticleBinding, article_id: post.id, community_id: f.site.id)
    receipt = Repo.get_by!(CommandReceipt, command_id: f.command)
    event = Repo.get_by!(ArticleEvent, operation_ref: receipt.operation_ref, type: :publish)
    public = Repo.get!(ArticlePublic, post.id)
    assert event.article_id == post.id
    assert event.source_community_id == f.site.id
    assert event.after_snapshot_id == public.snapshot_id

    assert Repo.get_by!(Event, operation_ref: receipt.operation_ref, event: "article.published").resource_id ==
             post.id

    assert {1, _} =
             Repo.insert_all(f.captures, [
               %{
                 operation_ref: receipt.operation_ref,
                 community_ref: f.site.ref,
                 revision: revision
               }
             ])

    assert {:ok, [instance]} = BindingInstances.resolve_active_scopes_in_transaction([binding])
    assert instance.open_operation_ref == receipt.operation_ref
    assert instance.physical_binding_id == binding.id
    assert instance.article_id == post.id
    assert instance.community_ref == f.site.ref
    assert {:ok, %{scope_type: :binding, scope_ref: scope}} = BindingInstances.scope(instance)
    assert scope == instance.id

    %{id: post.id, revision: revision, event: event, scope: scope}
  end

  defp readable?(f, id, site) do
    dashboard = Repo.get_by!(CMS.Model.CommunityDashboard, community_id: site.id)
    gate = CMS.Gate.scope(Article, f.reader, :read, ArticleContext.public(:post))

    target =
      where(
        gate,
        [article],
        article.id == ^id and as(:gate_article_binding).community_id == ^site.id
      )

    CMS.Communities.Enable.thread?(%{dashboard: dashboard}, :post) == {:ok, :post} and
      Repo.exists?(target)
  end

  defp rule(f) do
    from(r in f.table, where: r.community_ref == ^f.site.ref)
  end

  defp publish(f) do
    create_published_article(f.site, :post, f.attrs, f.owner, command_id: f.command)
  end

  defp captured_revision(f, source) do
    Repo.one(
      from(c in f.captures,
        where: c.operation_ref == ^source.event.operation_ref and c.community_ref == ^f.site.ref,
        select: c.revision
      )
    )
  end

  defp verify_source(f, source, current_revision \\ 1) do
    Sandbox.unboxed_run(Repo, fn ->
      assert Repo.one!(from(r in rule(f), select: r.revision)) == current_revision
      assert captured_revision(f, source) == source.revision
      assert {:ok, post} = publish(f)
      assert post.id == source.id
      assert captured_revision(f, source) == source.revision

      assert Repo.get_by!(ArticleEvent, operation_ref: source.event.operation_ref, type: :publish) ==
               source.event

      assert Repo.get!(ArticlePublic, post.id).snapshot_id == source.event.after_snapshot_id

      assert readable?(f, post.id, f.site)
      refute readable?(f, post.id, f.other)

      scopes =
        Repo.all(
          from(i in CMS.Model.BindingInstance, where: i.article_id == ^post.id, select: i.id)
        )

      assert scopes == [source.scope]
      assert {:ok, instance} = BindingInstances.history(source.scope)
      assert instance.open_operation_ref == source.event.operation_ref
      assert is_nil(instance.closed_at)
    end)
  end
end
