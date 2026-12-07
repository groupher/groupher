defmodule GroupherServer.Test.AlertWall.ReportSqlTest do
  @moduledoc "核对举报首次、重放、已有处理项及跨阈值的实际 GraphQL SQL。"
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{AlertWall, CMS, Repo}
  alias AlertWall.Model.{Action, Item, UserReport}
  alias CMS.Model.{CommentBody, CommentReviewBlock, CommandReceipt}
  alias GroupherServerWeb.Schema

  @mutation """
  mutation ReportSql($input: AlertReportInput!, $commandId: ID!) {
    submitReport(input: $input, commandId: $commandId) { id reportType targetId }
  }
  """

  test "four report paths keep canonical results, idempotency and atomic threshold" do
    old = Application.fetch_env!(:groupher_server, :cms_review_report_threshold)
    Application.put_env(:groupher_server, :cms_review_report_threshold, 3)
    on_exit(fn -> Application.put_env(:groupher_server, :cms_review_report_threshold, old) end)
    {community, post, _, author} = mock_article(:post)

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        article_inner_id(post, community),
        mock_comment("Report SQL target"),
        author,
        Ecto.UUID.generate()
      )

    version = Repo.get_by!(CommentBody, comment_id: comment.id).version

    actors =
      Enum.map(1..3, fn _ ->
        {:ok, user} = db_insert(:user)
        user
      end)

    [first_actor, second_actor, third_actor] = actors
    command_id = Ecto.UUID.generate()

    input = %{
      "target" => %{
        "type" => "COMMENT",
        "observedVersion" => version,
        "comment" => %{
          "article" => %{
            "community" => community.slug,
            "thread" => "POST",
            "innerId" => to_string(article_inner_id(post, community))
          },
          "innerId" => to_string(comment.inner_id)
        }
      },
      "reportType" => "SPAM",
      "details" => "Please review this comment"
    }

    run = fn actor, id ->
      Absinthe.run(@mutation, Schema,
        variables: %{"input" => input, "commandId" => id},
        context: %{cur_user: actor}
      )
    end

    {first, first_sql} = capture(:first, fn -> run.(first_actor, command_id) end)
    {replay, replay_sql} = capture(:replay, fn -> run.(first_actor, command_id) end)
    {existing, _} = capture(:existing_item, fn -> run.(second_actor, Ecto.UUID.generate()) end)
    {threshold, _} = capture(:threshold, fn -> run.(third_actor, Ecto.UUID.generate()) end)

    [first_result, replay_result, existing_result, threshold_result] =
      Enum.map([first, replay, existing, threshold], fn result ->
        assert {:ok, response} = result
        refute Map.has_key?(response, :errors), inspect(response)
        response.data["submitReport"]
      end)

    assert replay_result == first_result
    sql = first_sql.queries

    bindings =
      Enum.with_index(sql)
      |> Enum.filter(fn {row, _} -> row.source == "article_bindings" end)
      |> Enum.map(&elem(&1, 1))

    assert [before_lock, after_lock] = bindings
    admission = Enum.find_index(sql, &String.contains?(&1.sql, "FOR SHARE"))
    parent_lock = Enum.find_index(sql, &String.contains?(&1.sql, "pg_advisory_xact_lock_shared"))
    comment_lock = Enum.find_index(sql, &String.contains?(&1.sql, "pg_advisory_xact_lock("))

    lifecycle_lock =
      Enum.find_index(sql, &(&1.source == "comments" and String.contains?(&1.sql, "FOR UPDATE")))

    assert before_lock < admission and admission < parent_lock and parent_lock < after_lock
    assert after_lock < comment_lock and comment_lock < lifecycle_lock

    assert Enum.uniq(Enum.map([first_result, existing_result, threshold_result], & &1["id"]))
           |> length() == 3

    reports =
      Repo.all(from(report in UserReport, where: report.target_id == ^to_string(comment.id)))

    assert length(reports) == 3
    [item_id] = reports |> Enum.map(& &1.item_id) |> Enum.uniq()
    assert Repo.get!(Item, item_id).status == :open
    assert Repo.aggregate(from(action in Action, where: action.item_id == ^item_id), :count) == 3

    assert Repo.aggregate(
             from(block in CommentReviewBlock,
               where:
                 block.comment_id == ^comment.id and
                   block.type == :report_threshold_hold and is_nil(block.resolved_at)
             ),
             :count
           ) == 1

    # 沿用当前合同：目标已不可见时，入口拒绝；不会绕过准入直接返回旧回执。
    assert {:ok, hidden} = run.(first_actor, command_id)
    assert hidden.errors != []
    assert Repo.get_by!(CommandReceipt, command_id: command_id).initiator_type == "user"

    refute Enum.any?(
             first_sql.queries,
             &(&1.source == "user_reports" and String.starts_with?(&1.sql, "SELECT"))
           )

    refute Enum.any?(
             replay_sql.queries,
             &String.starts_with?(&1.sql, ~s(INSERT INTO "alert_wall"))
           )
  end

  test "replay validates intent, reporter and request community before returning the current report" do
    {community, post, comment, actor, input} = report_fixture()
    id = Ecto.UUID.generate()
    assert {:ok, first} = submit(input, actor, id)
    refute Map.has_key?(first, :errors)
    report_id = String.to_integer(first.data["submitReport"]["id"])
    receipt = Repo.get_by!(CommandReceipt, command_id: id, initiator_key: to_string(actor.id))
    assert receipt.confirmation["data"] == %{"report_id" => report_id}

    assert Map.keys(receipt.confirmation) |> Enum.sort() == [
             "data",
             "operation",
             "schema_version"
           ]

    assert {:ok, changed} = submit(%{input | "details" => "Changed report intent"}, actor, id)
    assert changed.errors != []
    assert {:ok, changed_type} = submit(%{input | "reportType" => "OTHER"}, actor, id)
    assert changed_type.errors != []

    {:ok, other} = db_insert(:user)
    assert {:ok, other_result} = submit(input, other, id)
    refute Map.has_key?(other_result, :errors)
    assert other_result.data["submitReport"]["id"] != to_string(report_id)

    {:ok, destination} = mock_community(actor)

    assert {:ok, {:ok, _}} =
             Repo.transaction(fn -> CMS.Articles.BindingPersist.mirror(post, destination) end)

    mirror_input =
      put_in(input, ["target", "comment", "article"], %{
        "community" => destination.slug,
        "thread" => "POST",
        "innerId" => to_string(article_inner_id(post, destination))
      })

    assert {:ok, moved} = submit(mirror_input, actor, id)
    assert moved.errors != []

    assert {:ok, _} = AlertWall.withdraw_report(report_id, actor, Ecto.UUID.generate())
    assert {:ok, replay} = submit(input, actor, id)
    refute Map.has_key?(replay, :errors)
    report = Repo.get!(UserReport, report_id)
    assert report.withdrawn_at != nil
    # 领域调用重放返回当前举报，不能使用首次响应中的旧状态。
    target = %{
      owner: :cms,
      target_type: :comment,
      target_id: to_string(comment.id),
      parent_article_id: post.id,
      community_id: nil,
      reported_in_community_id: community.id,
      observed_version: Repo.get_by!(CommentBody, comment_id: comment.id).version
    }

    assert {:ok, current} = AlertWall.submit_report(target, :spam, input["details"], actor, id)
    assert current.withdrawn_at == report.withdrawn_at

    assert Repo.aggregate(
             from(row in UserReport, where: row.target_id == ^to_string(comment.id)),
             :count
           ) == 2

    assert {:ok, anonymous} =
             Absinthe.run(@mutation, Schema,
               variables: %{"input" => input, "commandId" => Ecto.UUID.generate()},
               context: %{}
             )

    assert anonymous.errors != []
  end

  test "failure after report insertion rolls back the report, item, action and receipt" do
    {_community, _post, comment, actor, input} = report_fixture()
    old = Application.fetch_env!(:groupher_server, :cms_review_report_threshold)
    Application.put_env(:groupher_server, :cms_review_report_threshold, 0)
    on_exit(fn -> Application.put_env(:groupher_server, :cms_review_report_threshold, old) end)
    command_id = Ecto.UUID.generate()
    assert_raise ArgumentError, fn -> submit(input, actor, command_id) end
    refute Repo.get_by(CommandReceipt, command_id: command_id)
    refute Repo.get_by(UserReport, target_id: to_string(comment.id))
    refute Repo.get_by(Item, target_type: :comment, target_id: to_string(comment.id))
  end

  defp report_fixture do
    {community, post, _, author} = mock_article(:post)

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        article_inner_id(post, community),
        mock_comment("A report contract target"),
        author,
        Ecto.UUID.generate()
      )

    {:ok, actor} = db_insert(:user)

    input = %{
      "target" => %{
        "type" => "COMMENT",
        "observedVersion" => Repo.get_by!(CommentBody, comment_id: comment.id).version,
        "comment" => %{
          "article" => %{
            "community" => community.slug,
            "thread" => "POST",
            "innerId" => to_string(article_inner_id(post, community))
          },
          "innerId" => to_string(comment.inner_id)
        }
      },
      "reportType" => "SPAM",
      "details" => "Contract test report"
    }

    {community, post, comment, actor, input}
  end

  defp submit(input, actor, command_id) do
    Absinthe.run(@mutation, Schema,
      variables: %{"input" => input, "commandId" => command_id},
      context: %{cur_user: actor}
    )
  end

  defp capture(name, run) do
    owner = self()
    ref = make_ref()

    :ok =
      :telemetry.attach(
        ref,
        Repo.config()[:telemetry_prefix] ++ [:query],
        fn _, times, meta, {owner, ref} ->
          if self() == owner or owner in Process.get(:"$callers", []) do
            send(
              owner,
              {ref,
               %{
                 source: meta.source,
                 sql: meta.query,
                 query_ms: ms(times[:query_time]),
                 queue_ms: ms(times[:queue_time]),
                 decode_ms: ms(times[:decode_time])
               }}
            )
          end
        end,
        {owner, ref}
      )

    try do
      {elapsed, result} = :timer.tc(run)
      rows = drain(ref, [])
      sample = %{sql_count: length(rows), elapsed_ms: elapsed / 1000, queries: rows}
      IO.puts("report #{name}: #{sample.sql_count} SQL")

      if dir = System.get_env("REPORT_SQL_EVIDENCE_DIR") do
        File.mkdir_p!(dir)
        File.write!(Path.join(dir, "#{name}.json"), Jason.encode!(sample, pretty: true))
      end

      {result, sample}
    after
      :telemetry.detach(ref)
    end
  end

  defp ms(nil), do: 0
  defp ms(time), do: System.convert_time_unit(time, :native, :microsecond) / 1000

  defp drain(ref, acc) do
    receive do
      {^ref, row} -> drain(ref, [row | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end
end
