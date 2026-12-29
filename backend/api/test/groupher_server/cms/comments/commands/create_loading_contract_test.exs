defmodule GroupherServer.Test.CMS.Comments.Commands.CreateLoadingContractTest do
  @moduledoc false

  use GroupherServer.TestMate, async: false

  alias GroupherServer.{Accounts, CMS}
  alias CMS.Comments.Commands.Create
  alias CMS.Model.Comment
  alias Accounts.Model.User

  test "projection create and both top-level/reply replay reload current canonical resources" do
    {community, article, _attrs, user} = mock_article(:post)
    projection = %{article_id: article.id, community: community}
    create_id = Ecto.UUID.generate()

    assert {:ok, first} =
             Create.create(:post, projection, mock_comment("projection comment"), user, create_id)

    assert first.article.id == article.id
    assert first.community.id == community.id
    assert %Comment{thread: :post, author: %User{id: author_id}} = first.comment
    assert author_id == user.id

    assert {:ok, replayed} =
             Create.create(:post, projection, mock_comment("projection comment"), user, create_id)

    assert replayed.comment.id == first.comment.id
    assert replayed.article.id == article.id
    assert replayed.community.id == community.id
    assert replayed.comment.author.id == user.id

    reply_id = Ecto.UUID.generate()

    assert {:ok, first_reply} =
             Create.reply(first.comment, mock_comment("reply"), user, reply_id)

    assert first_reply.comment.reply_to_comment_id == first.comment.id
    assert first_reply.comment.author.id == user.id
    assert first_reply.article.id == article.id

    assert {:ok, replayed_reply} =
             Create.reply(first.comment, mock_comment("reply"), user, reply_id)

    assert replayed_reply.comment.id == first_reply.comment.id
    assert replayed_reply.comment.reply_to_comment.author.id == user.id
    assert replayed_reply.article.id == article.id
    assert replayed_reply.community.id == community.id
  end

  test "a new Post comment returns from the current binding without opening article content" do
    {community, article, _, owner} = mock_article(:post)
    {:ok, user} = db_insert(:user)
    command_id = Ecto.UUID.generate()
    body = mock_comment("post comment result")

    {{:ok, first}, statements} =
      capture_statements(fn -> Create.create(:post, article, body, user, command_id) end)

    {before_numbering, from_numbering} =
      Enum.split_while(statements, fn sql ->
        not (String.starts_with?(sql, ~s(UPDATE "cms"."articles")) and
               String.contains?(sql, "next_comment_inner_id"))
      end)

    assert [numbering | _] = from_numbering
    assert numbering =~ "next_floor"

    assert [admission] =
             Enum.filter(before_numbering, &(&1 =~ "pg_try_advisory_xact_lock_shared"))

    assert admission =~ ~s("cms"."community_lifecycles")
    assert admission =~ "FOR SHARE"
    assert admission =~ "pg_advisory_xact_lock_shared"
    assert Enum.count(before_numbering, &String.contains?(&1, ~s("review_bot_configs"))) == 1
    refute Enum.any?(statements, &String.contains?(&1, ~s("article_participants")))
    refute Enum.any?(from_numbering, &String.contains?(&1, ~s("review_bot_configs")))

    {before_summary, [_summary | _]} =
      Enum.split_while(from_numbering, fn sql ->
        not (sql =~ ~s("cms"."article_stats") and sql =~ "FOR UPDATE")
      end)

    assert Enum.any?(
             before_summary,
             &String.starts_with?(&1, ~s(INSERT INTO "cms"."comment_lifecycles"))
           )

    for table <- ["artiment_reviews", "analysis_metric_events", "mention_relations"] do
      refute Enum.any?(statements, &String.starts_with?(&1, ~s(INSERT INTO "cms"."#{table}")))
    end

    assert Enum.count(
             from_numbering,
             &String.starts_with?(&1, ~s(INSERT INTO "cms"."outbox_events"))
           ) == 2

    receipt = Repo.get_by!(CMS.Model.CommandReceipt, command_id: command_id)

    assert [
             %{event: "comment.inbox_delivery", resource_type: "comment_notice"} = delivery,
             %{event: "comment.post_created", resource_type: "article"} = creation
           ] =
             Repo.all(
               from(e in CMS.Outbox.Event,
                 where: e.operation_ref == ^receipt.operation_ref,
                 order_by: e.event
               )
             )

    assert creation.resource_id == article.id
    assert creation.data["comment_id"] == first.comment.id
    assert delivery.data == %{"origin_ref" => delivery.resource_id}

    assert %{
             type: "post_comment_noticed",
             operation_ref: operation_ref,
             payload: %{"comment_id" => comment_id, "recipient_id" => recipient_id}
           } = Repo.get!(GroupherServer.EventHub.Model.Event, delivery.resource_id)

    assert operation_ref == receipt.operation_ref
    assert comment_id == first.comment.id
    assert recipient_id == owner.id

    reads =
      statements
      |> Enum.drop_while(&(not String.starts_with?(&1, ~s(UPDATE "cms"."command_receipts"))))
      |> Enum.filter(&String.starts_with?(&1, "SELECT"))

    assert [confirmation_query] = reads
    assert confirmation_query =~ ~s("cms"."comments")
    assert confirmation_query =~ ~s("users")
    assert confirmation_query =~ ~s("cms"."article_bindings")
    refute confirmation_query =~ ~s("cms"."article_snapshot_bodies")
    assert first.article.community.id == community.id
    assert first.comment.request_community_slug == community.slug

    {{:ok, repeated}, replay_statements} =
      capture_statements(fn -> Create.create(:post, article, body, user, command_id) end)

    assert {repeated.comment.id, repeated.article.inner_id, repeated.command_id} ==
             {first.comment.id, first.article.inner_id, command_id}

    assert confirmation_query in replay_statements

    refute Enum.any?(
             replay_statements,
             &String.starts_with?(&1, ~s(INSERT INTO "cms"."outbox_events"))
           )

    {{:ok, next}, next_statements} =
      capture_statements(fn ->
        Create.create(:post, article, body, user, Ecto.UUID.generate())
      end)

    assert [recipient_gate_query] =
             Enum.filter(next_statements, &String.contains?(&1, ~s("comment_review_blocks")))

    assert recipient_gate_query =~ ~r/^SELECT [a-z0-9]+\."id" FROM "cms"\."comments"/
    assert recipient_gate_query =~ ~r/[a-z0-9]+\."id" = ANY\(\$\d+\)/
    assert recipient_gate_query =~ ~s("cms"."comment_lifecycles")
    refute recipient_gate_query =~ ~s("cms"."article_snapshot_bodies")
    refute recipient_gate_query =~ ~s("cms"."comment_bodies")
    assert next.comment.floor == first.comment.floor + 1
  end

  defp capture_statements(fun) do
    statements = make_ref()
    owner = self()
    event = Keyword.fetch!(Repo.config(), :telemetry_prefix) ++ [:query]

    :ok =
      :telemetry.attach(
        statements,
        event,
        fn _, _, metadata, _ ->
          if self() == owner, do: send(owner, {statements, metadata.query})
        end,
        nil
      )

    try do
      {fun.(), drain_statements(statements, [])}
    after
      :telemetry.detach(statements)
    end
  end

  defp drain_statements(ref, acc) do
    receive do
      {^ref, sql} -> drain_statements(ref, [sql | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end
end
