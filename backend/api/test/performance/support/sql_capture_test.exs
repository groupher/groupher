defmodule GroupherServer.Performance.SqlCaptureTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  alias GroupherServer.Performance
  alias Performance.SqlCapture

  test "includes owner and joined child SQL with no fixture or parameter data" do
    {:ok, user} = db_insert(:user, mock_attrs(:user))

    {_, evidence} =
      SqlCapture.capture("capture-test", "FixtureRead", fn ->
        assert Repo.get!(User, user.id).id == user.id
        task = Task.async(fn -> Repo.get!(User, user.id) end)
        assert Task.await(task).id == user.id

        assert {:ok, _} =
                 Repo.transact(fn ->
                   {:ok, Repo.one(from(u in User, select: u.id, where: u.id == ^user.id))}
                 end)

        %{"data" => %{"success" => true}}
      end)

    assert evidence.status == "collected"
    reads = Enum.filter(evidence.queries, &(&1.source == "users"))
    assert length(reads) == 3
    assert Enum.all?(reads, &(&1.rows == 1))
    assert Enum.filter(evidence.queries, &(&1.verb in ~w(BEGIN COMMIT))) |> length() == 2
    refute Jason.encode!(evidence) =~ user.login
    attribution_enabled = System.get_env("SCENARIO_SQL_ATTRIBUTION") == "1"
    assert Enum.all?(evidence.queries, &(Map.has_key?(&1, :normalizedSql) == attribution_enabled))
  end

  test "marks preview relations in joins and subqueries without exposing SQL by default" do
    previous = System.get_env("SCENARIO_SQL_ATTRIBUTION")

    on_exit(fn ->
      if previous do
        System.put_env("SCENARIO_SQL_ATTRIBUTION", previous)
      else
        System.delete_env("SCENARIO_SQL_ATTRIBUTION")
      end
    end)

    for mode <- ["0", "1"] do
      System.put_env("SCENARIO_SQL_ATTRIBUTION", mode)

      {_, evidence} =
        SqlCapture.capture("preview-relations", "FixtureRead", fn ->
          Repo.all(from(u in User, select: u.id, limit: 1))

          :telemetry.execute([:groupher_server, :repo, :query], %{query_time: 0}, %{
            query:
              ~s|SELECT a.id FROM "cms"."articles" AS a LEFT JOIN "cms"."interaction_member_previews" AS p ON true WHERE EXISTS (SELECT 1 FROM cms.interaction_consumer_progress WHERE target_ref = $1)|,
            source: "articles",
            params: ["private-value"],
            result: {:ok, %{num_rows: 1}}
          })

          {:ok, :read}
        end)

      [normal, forbidden] = evidence.queries
      assert normal.previewRelations == []

      assert forbidden.previewRelations ==
               ~w(interaction_member_previews interaction_consumer_progress)

      assert Map.has_key?(forbidden, :normalizedSql) == (mode == "1")
      refute Jason.encode!(evidence) =~ "private-value"
    end
  end

  test "counts distinct bindings only within a SQL shape and never publishes binding values" do
    {:ok, first} = db_insert(:user)
    {:ok, second} = db_insert(:user)

    {_, evidence} =
      SqlCapture.capture("bindings", "FixtureRead", fn ->
        Repo.get_by!(User, login: first.login)
        Repo.get_by!(User, login: first.login)
        Repo.get_by!(User, login: second.login)
        Repo.all(from(u in User, where: u.id in ^[first.id, second.id]))
        Repo.all(from(u in User, where: u.id in ^[second.id]))

        :telemetry.execute(
          [:groupher_server, :repo, :query],
          %{query_time: 0},
          %{query: "SELECT 1", source: "synthetic", result: {:ok, %{num_rows: 1}}}
        )

        {:ok, :read}
      end)

    assert evidence.status == "collected"
    assert Enum.any?(evidence.repeatedQueries, &(&1.count == 3 and &1.distinctBindings == 2))
    batch_reads = Enum.filter(evidence.repeatedQueries, &(&1.source == "users" and &1.count != 3))
    assert Enum.sum_by(batch_reads, & &1.count) == 2

    assert Enum.any?(
             evidence.repeatedQueries,
             &(&1.source == "synthetic" and is_nil(&1.distinctBindings) and
                 &1.fingerprint == SqlCapture.digest("SELECT ?"))
           )

    assert Enum.all?(evidence.queries, &(not Map.has_key?(&1, :binding)))
    refute Jason.encode!(evidence) =~ first.login
    refute Jason.encode!(evidence) =~ second.login
  end

  test "includes Ecto parallel preloads and a Dataloader batch" do
    {community, post, _, user} = mock_article(:post)
    id = article_inner_id(post, community)

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        id,
        mock_comment(),
        user,
        Ecto.UUID.generate()
      )

    comment = Repo.get!(Comment, comment.id)

    loader =
      Dataloader.new()
      |> Dataloader.add_source(
        :users,
        Dataloader.KV.new(fn :by_id, ids ->
          from(u in User, where: u.id in ^Enum.to_list(ids))
          |> Repo.all()
          |> Map.new(&{&1.id, &1})
        end)
      )
      |> Dataloader.load(:users, :by_id, user.id)

    {_, evidence} =
      SqlCapture.capture("loaders", "FixtureRead", fn ->
        loaded = Repo.preload(comment, [:author, :body])
        assert Ecto.assoc_loaded?(loaded.author)
        assert Ecto.assoc_loaded?(loaded.body)

        assert Dataloader.run(loader)
               |> Dataloader.get(:users, :by_id, user.id)
               |> Map.fetch!(:id) == user.id

        %{"data" => %{"success" => true}}
      end)

    assert evidence.status == "collected"
    assert Enum.count(evidence.queries, &(&1.verb == "SELECT")) == 3
    assert Enum.any?(evidence.queries, &(&1.source == "users" and &1.origin == "child"))
  end

  test "marks a detached SQL process as unattributed even when the response succeeds" do
    {:ok, user} = db_insert(:user, mock_attrs(:user))

    {_, evidence} =
      SqlCapture.capture("missing-parent", "FixtureRead", fn ->
        assert Repo.get!(User, user.id).id == user.id
        caller = self()

        spawn(fn ->
          Repo.get!(User, user.id)
          send(caller, :unattributed_done)
        end)

        assert_receive :unattributed_done, 5_000
        %{"data" => %{"success" => true}}
      end)

    assert evidence.unattributed > 0
    assert evidence.status == "collection-failed"
  end

  test "concurrent request windows each credit only their own queries" do
    {:ok, user} = db_insert(:user, mock_attrs(:user))
    test = self()

    workers =
      for name <- ["first", "second"] do
        spawn(fn ->
          {_, sample} =
            SqlCapture.capture(name, "FixtureRead", fn ->
              send(test, {:sampling, self()})

              receive do
                :query -> Repo.get!(User, user.id)
              end

              send(test, {:queried, self()})

              receive do
                :finish -> %{"data" => %{"success" => true}}
              end
            end)

          send(test, {:evidence, sample})
        end)
      end

    for pid <- workers, do: assert_receive({:sampling, ^pid}, 5_000)
    Enum.each(workers, &send(&1, :query))
    for pid <- workers, do: assert_receive({:queried, ^pid}, 5_000)
    Enum.each(workers, &send(&1, :finish))

    for _ <- workers do
      assert_receive {:evidence, sample}, 5_000
      assert sample.status == "collected"
      assert [%{source: "users"}] = sample.queries
    end
  end

  test "a GraphQL error and an empty measurement cannot contribute valid samples" do
    {:ok, user} = db_insert(:user, mock_attrs(:user))

    {_, error} =
      SqlCapture.capture("error", "FixtureRead", fn ->
        Repo.get!(User, user.id)
        %{"errors" => [%{"message" => "private text"}]}
      end)

    assert error.status == "execution-failed"
    refute Jason.encode!(error) =~ "private text"
    {_, empty} = SqlCapture.capture("empty", "FixtureRead", fn -> %{"data" => %{}} end)
    assert empty.status == "collection-failed"

    assert_raise RuntimeError, "probe", fn ->
      SqlCapture.capture("exception", "FixtureRead", fn -> raise "probe" end)
    end

    {_, after_error} = SqlCapture.capture("after", "FixtureRead", fn -> %{"data" => %{}} end)
    assert after_error.status == "collection-failed"
  end
end
