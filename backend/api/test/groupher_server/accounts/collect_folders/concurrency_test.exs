defmodule GroupherServer.Test.Accounts.CollectFolders.ConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import GroupherServer.Support.Factory

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{Accounts, CMS, Repo}
  alias CMS.Model.Article
  alias CMS.Interactions.Model.InteractionEvent

  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"
  @moduletag timeout: 60_000

  setup do
    id = make_ref()
    :ok = :telemetry.attach(id, [:groupher_server, :repo, :query], &__MODULE__.on_query/4, nil)
    on_exit(fn -> :telemetry.detach(id) end)
    :ok
  end

  for {left, right, initial, expected} <- [
        {:add_post, :add_post, [], {2, 0}},
        {:add_post, :add_blog, [], {1, 1}},
        {:add_post, :remove_blog, [:right], {1, 0}},
        {:remove_post, :remove_blog, [:left, :right], {0, 0}}
      ] do
    test "concurrent folder #{left} and #{right} preserve entry counters" do
      Sandbox.unboxed_run(Repo, fn ->
        {community, first, _, owner} = mock_article(:post)
        thread = if unquote(right) == :add_post, do: :post, else: :blog
        {_, second, _, _} = mock_article(thread, community, owner)
        cleanup_sites([community])
        {:ok, actor} = db_insert(:user)
        {:ok, folder} = Accounts.CollectFolders.create(%{title: "concurrent folder"}, actor)
        cleanup_folder(folder.id)

        for side <- unquote(initial) do
          article = if side == :left, do: first, else: second
          assert {:ok, _} = Accounts.CollectFolders.add(article, folder.id, actor)
        end

        tasks =
          for {article, operation} <- [{first, unquote(left)}, {second, unquote(right)}] do
            connection(fn ->
              receive do
                :start ->
                  run =
                    if operation in [:add_post, :add_blog],
                      do: &Accounts.CollectFolders.add_payload/4,
                      else: &Accounts.CollectFolders.remove_payload/4

                  run.(article, folder.id, actor, Ecto.UUID.generate())
              end
            end)
          end

        Enum.each(tasks, &send(&1.pid, :start))
        Enum.each(tasks, fn task -> assert {:ok, _} = Task.await(task, 10_000) end)
        assert_folder_counts(folder.id, unquote(Macro.escape(expected)))
      end)
    end
  end

  test "collection add and remove hold the folder row lock until commit" do
    Sandbox.unboxed_run(Repo, fn ->
      {community, article, _, actor} = mock_article(:post)
      cleanup_sites([community])
      {:ok, folder} = Accounts.CollectFolders.create(%{title: "locked folder"}, actor)
      cleanup_folder(folder.id)

      for command <- [
            &Accounts.CollectFolders.add_payload/4,
            &Accounts.CollectFolders.remove_payload/4
          ] do
        with_paused_command(
          fn -> command.(article, folder.id, actor, Ecto.UUID.generate()) end,
          fn holder ->
            owner = self()

            waiter =
              connection(fn ->
                send(owner, {:folder_waiter, backend_pid()})

                Repo.transaction(fn ->
                  Repo.one!(
                    from(f in Accounts.Model.CollectFolder,
                      where: f.id == ^folder.id,
                      lock: "FOR UPDATE"
                    )
                  )
                end)
              end)

            assert_receive {:folder_waiter, backend}, 2_000
            refute backend == holder

            assert Enum.any?(1..80, fn _ ->
                     Repo.exists?(
                       from(a in "pg_stat_activity",
                         where:
                           a.pid == ^backend and
                             fragment("? = ANY(pg_blocking_pids(?))", ^holder, a.pid)
                       )
                     ) ||
                       (
                         Process.sleep(15)
                         false
                       )
                   end)

            assert Task.yield(waiter, 0) == nil
            # The holder commits after this callback returns. The waiter then acquires the row.
            send(owner, {:folder_waiter_task, waiter})
          end
        )

        assert_receive {:folder_waiter_task, waiter}
        assert {:ok, _} = Task.await(waiter, 5_000)
      end

      assert_folder_counts(folder.id, {0, 0})
    end)
  end

  test "concurrent collection receipt replay commits one entry and event" do
    Sandbox.unboxed_run(Repo, fn ->
      {community, article, _, actor} = mock_article(:post)
      cleanup_sites([community])
      {:ok, folder} = Accounts.CollectFolders.create(%{title: "replayed folder"}, actor)
      cleanup_folder(folder.id)

      for {run, action, expected} <- [
            {&Accounts.CollectFolders.add_payload/4, :add, {1, 0}},
            {&Accounts.CollectFolders.remove_payload/4, :remove, {0, 0}}
          ] do
        command_id = Ecto.UUID.generate()

        tasks =
          for _ <- 1..2 do
            connection(fn ->
              receive do
                :start -> run.(article, folder.id, actor, command_id)
              end
            end)
          end

        Enum.each(tasks, &send(&1.pid, :start))
        Enum.each(tasks, fn task -> assert {:ok, _} = Task.await(task, 10_000) end)
        assert_folder_counts(folder.id, expected)

        assert Repo.aggregate(
                 from(e in InteractionEvent,
                   where:
                     e.article_ref == ^article.id and e.type == :collect and e.action == ^action
                 ),
                 :count
               ) == 1
      end
    end)
  end

  defp cleanup_folder(folder_id) do
    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.delete_all(
          from(e in Accounts.Model.CollectFolderEntry, where: e.folder_id == ^folder_id)
        )

        Repo.delete_all(from(f in Accounts.Model.CollectFolder, where: f.id == ^folder_id))
      end)
    end)
  end

  defp assert_folder_counts(folder_id, {post_count, blog_count}) do
    folder = Repo.get!(Accounts.Model.CollectFolder, folder_id)
    assert folder.total_count == post_count + blog_count
    assert folder.meta.post_count == post_count
    assert folder.meta.blog_count == blog_count
    assert folder.meta.has_post == post_count > 0
    assert folder.meta.has_blog == blog_count > 0

    entries =
      Repo.all(
        from(entry in Accounts.Model.CollectFolderEntry,
          join: article in Article,
          on: article.id == entry.article_id,
          where: entry.folder_id == ^folder_id,
          select: article.thread
        )
      )

    assert Enum.frequencies(entries) ==
             Map.new(Enum.reject([post: post_count, blog: blog_count], fn {_, n} -> n == 0 end))
  end

  defp cleanup_sites(communities) do
    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        for community <- communities do
          assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(community.slug)
        end
      end)
    end)
  end

  defp connection(fun) do
    Task.async(fn -> Sandbox.unboxed_run(Repo, fn -> Repo.checkout(fun) end) end)
  end

  defp with_paused_command(command, check) do
    owner = self()

    holder =
      connection(fn ->
        Process.put(__MODULE__, {owner, backend_pid()})
        command.()
      end)

    assert_receive {:holding, worker, pid}, 5_000

    try do
      check.(pid)
    after
      send(worker, :release)
      assert {:ok, _} = Task.await(holder, 10_000)
    end
  end

  @doc false
  def on_query(_event, _measurements, %{query: query}, _config) do
    case Process.get(__MODULE__) do
      {owner, pid} ->
        if folder_lock?(query) do
          Process.delete(__MODULE__)
          send(owner, {:holding, self(), pid})

          receive do
            :release -> :ok
          after
            10_000 -> raise "admission barrier timed out"
          end
        end

      nil ->
        :ok
    end
  end

  defp backend_pid do
    Repo.one!(
      from(a in "pg_stat_activity", where: a.pid == fragment("pg_backend_pid()"), select: a.pid)
    )
  end

  defp folder_lock?(query) do
    String.starts_with?(query, "SELECT") and
      String.contains?(query, ~s(FROM "accounts"."collect_folders")) and
      String.contains?(query, "FOR UPDATE")
  end
end
