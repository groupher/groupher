defmodule GroupherServer.Test.Subs.CommandConcurrencyTest do
  @moduledoc "两个独立连接竞争同一本人选择，核验真实锁等待、修订和命令幂等。"

  use ExUnit.Case, async: false

  import Ecto.Query
  import GroupherServer.Support.Factory

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{CMS, Repo, Subs}
  alias CMS.Model.{CommandReceipt, Community}
  alias Subs.Model.{Condition, ConditionChannel, RuleDomain, Subscription}

  @moduletag :committed
  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"
  @request %{action: :select, subscription_id: 0, revision: 0}

  setup do
    key = :subs_community_commands
    original = Application.get_env(:groupher_server, key)
    Application.put_env(:groupher_server, key, true)

    on_exit(fn ->
      if is_nil(original) do
        Application.delete_env(:groupher_server, key)
      else
        Application.put_env(:groupher_server, key, original)
      end
    end)

    Sandbox.unboxed_run(Repo, fn ->
      suffix = String.slice(Ecto.UUID.generate(), 0, 12)

      {:ok, actor} =
        db_insert(:user, login: "subs_#{suffix}", email: "subs_#{suffix}@example.org")

      {:ok, site} = mock_community(actor)

      on_exit(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          conditions = from(c in Condition, where: c.community_ref == ^site.ref)
          ids = Repo.all(from(c in conditions, select: c.id))
          Repo.delete_all(from(c in ConditionChannel, where: c.condition_id in ^ids))
          Repo.delete_all(conditions)
          Repo.delete_all(from(s in Subscription, where: s.community_ref == ^site.ref))
          Repo.delete_all(from(d in RuleDomain, where: d.community_ref == ^site.ref))
          assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(site.slug)
        end)
      end)

      %{actor: actor, site: site, command: Ecto.UUID.generate()}
    end)
  end

  test "相同命令并发重放只记一次", f do
    assert {{:ok, first}, {:ok, first}} = race(f, f.command)
    assert first.current.revision == 1
    check_single_result(f)
  end

  test "不同命令使用同一旧修订时只允许一方生效", f do
    stale = Ecto.UUID.generate()
    assert {{:ok, _}, {:error, _}} = race(f, stale)

    Sandbox.unboxed_run(Repo, fn ->
      refute Repo.get_by(CommandReceipt, command_id: stale)
    end)

    check_single_result(f)
  end

  test "同一话题容器并发写入只允许一份旧修订生效", f do
    original = Application.fetch_env(:groupher_server, :isolated_topic_commands)
    Application.put_env(:groupher_server, :isolated_topic_commands, true)

    on_exit(fn ->
      case original do
        {:ok, value} -> Application.put_env(:groupher_server, :isolated_topic_commands, value)
        :error -> Application.delete_env(:groupher_server, :isolated_topic_commands)
      end
    end)

    query = %{
      "version" => 1,
      "communities" => [f.site.ref],
      "sources" => [
        %{
          "resource" => "artiment",
          "filter" => %{"field" => "tag", "op" => "eq", "value" => "news"}
        }
      ]
    }

    request = Map.merge(@request, %{condition_id: 0, query: query})
    run = fn id -> Subs.update_topic(f.site, f.actor, id, request) end
    stale = Ecto.UUID.generate()
    assert {{:ok, %{current: [first]}}, {:error, _}} = race(f, stale, run)

    Sandbox.unboxed_run(Repo, fn ->
      assert first.revision == 1
      assert {:ok, [^first]} = Subs.current_topics(f.site, f.actor)
      assert Repo.get!(RuleDomain, f.site.ref).boundary == 1
      assert Repo.get!(Community, f.site.id).subscribers_count == 0
      assert Repo.get_by!(CommandReceipt, command_id: f.command)
      refute Repo.get_by(CommandReceipt, command_id: stale)
    end)
  end

  defp race(f, second_id) do
    race(f, second_id, fn id -> Subs.update_community(f.site, f.actor, id, @request) end)
  end

  defp race(f, second_id, run) do
    parent = self()

    first =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.transact_result(fn ->
            assert {:ok, result} = run.(f.command)
            send(parent, {:locked, backend_pid()})

            receive do
              :release -> {:ok, result}
            after
              10_000 -> {:error, :timeout}
            end
          end)
        end)
      end)

    assert_receive {:locked, holder}, 5_000

    second =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.transact_result(fn ->
            send(parent, {:waiting, backend_pid()})
            run.(second_id)
          end)
        end)
      end)

    try do
      assert_receive {:waiting, waiter}, 5_000
      refute holder == waiter
      assert blocked_by?(waiter, holder)
    after
      send(first.pid, :release)
    end

    {Task.await(first, 10_000), Task.await(second, 10_000)}
  end

  defp backend_pid do
    Repo.one!(
      from(a in "pg_stat_activity", where: a.pid == fragment("pg_backend_pid()"), select: a.pid)
    )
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

  defp check_single_result(f) do
    Sandbox.unboxed_run(Repo, fn ->
      assert Repo.get!(RuleDomain, f.site.ref).boundary == 1
      assert Repo.get!(Community, f.site.id).subscribers_count == 1

      assert Repo.aggregate(
               from(s in Subscription, where: s.community_ref == ^f.site.ref),
               :count
             ) == 1

      assert Repo.aggregate(from(c in Condition, where: c.community_ref == ^f.site.ref), :count) ==
               1

      assert Repo.get_by!(CommandReceipt, command_id: f.command)
    end)
  end
end
