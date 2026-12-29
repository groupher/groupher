defmodule GroupherServer.Test.CMS.MentionsMG1StorageTest do
  @moduledoc """
  用原生约束检验当前边及独立发生凭据。逻辑实例和发生取固定夹具。
  """

  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{ArticleBinding, ArticlePublic}
  alias CMS.Model.Mentions.{Receipt, Relation}

  setup do
    {community, post, _, author} = mock_article(:post)
    {:ok, recipient} = db_insert(:user)
    public = Repo.get!(ArticlePublic, post.id)
    now = DateTime.utc_now(:second)

    edge = %{
      id: Ecto.UUID.generate(),
      source_article_id: post.id,
      source_binding_ref: nil,
      target_user_id: recipient.id,
      target_binding_ref: nil,
      reference_type: :inline_mention,
      snapshot_id: public.snapshot_id,
      first_seen_at: now,
      occurrences_count: 1,
      positions: %{"items" => [%{"block_id" => "p1", "path" => [0, 0]}]},
      inserted_at: now,
      updated_at: now
    }

    receipt = %{
      instance_id: edge.id,
      scope_type: :binding,
      scope_ref: 101,
      source_type: :post,
      source_ref: post.id,
      recipient_id: recipient.id,
      occurrence_type: :publication,
      occurrence_ref: Ecto.UUID.generate(),
      selection_ref: public.snapshot_id,
      occurred_at: now,
      inserted_at: now,
      updated_at: now
    }

    {:ok, edge: edge, receipt: receipt, community: community, post: post, author: author}
  end

  test "空范围也唯一，引用类型与两侧逻辑范围独立", ctx do
    assert {1, _} = Repo.insert_all(Relation, [ctx.edge])
    duplicate = %{ctx.edge | id: Ecto.UUID.generate()}
    reject(Relation, duplicate, :unique_violation)
    reject(Relation, %{duplicate | source_binding_ref: 0}, :check_violation)
    reject(Relation, %{duplicate | target_binding_ref: 201}, :check_violation)
    assert {1, _} = Repo.insert_all(Relation, [%{duplicate | source_binding_ref: 101}])

    assert {1, _} =
             Repo.insert_all(Relation, [
               %{duplicate | id: Ecto.UUID.generate(), reference_type: :link}
             ])

    {_, target, _, _} = mock_article(:blog, ctx.community, ctx.author)

    scoped =
      duplicate
      |> Map.merge(%{
        id: Ecto.UUID.generate(),
        target_article_id: target.id,
        target_user_id: nil,
        source_binding_ref: 101,
        target_binding_ref: 201
      })

    assert {1, _} = Repo.insert_all(Relation, [scoped])
    reject(Relation, %{scoped | id: Ecto.UUID.generate()}, :unique_violation)

    assert {1, _} =
             Repo.insert_all(Relation, [
               %{scoped | id: Ecto.UUID.generate(), target_binding_ref: 202}
             ])

    assert {1, _} =
             Repo.insert_all(Relation, [
               %{scoped | id: Ecto.UUID.generate(), source_binding_ref: 102}
             ])
  end

  test "所有者、目标及位置必须完整，关系不可借用其他父文", ctx do
    row = ctx.edge
    reject(Relation, %{row | source_article_id: nil}, :check_violation)
    reject(Relation, Map.put(row, :normalized_url, "https://example.org"), :check_violation)
    reject(Relation, %{row | occurrences_count: 0}, :check_violation)
    reject(Relation, %{row | occurrences_count: 2}, :check_violation)
    reject(Relation, %{row | positions: %{}}, :check_violation)
    reject(Relation, %{row | target_user_id: 9_223_372_036_854_775_807}, :foreign_key_violation)

    binding =
      Repo.get_by!(ArticleBinding, article_id: ctx.post.id, community_id: ctx.community.id)

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               ctx.community,
               :post,
               binding.inner_id,
               mock_comment(),
               ctx.author,
               Ecto.UUID.generate()
             )

    target =
      Map.merge(row, %{
        target_user_id: nil,
        target_comment_id: comment.id,
        target_parent_id: ctx.post.id
      })

    reject(Relation, target, :check_violation)
    target = Map.put(target, :target_binding_ref, 101)
    reject(Relation, %{target | target_parent_id: Ecto.UUID.generate()}, :foreign_key_violation)
    assert {1, _} = Repo.insert_all(Relation, [target])
  end

  test "同实例按原范围保留独立发生，清边后仍保留终局证据", ctx do
    assert {1, _} = Repo.insert_all(Relation, [ctx.edge])
    assert {1, _} = Repo.insert_all(Receipt, [ctx.receipt])
    reject(Receipt, %{ctx.receipt | occurrence_ref: Ecto.UUID.generate()}, :unique_violation)
    other = %{ctx.receipt | scope_ref: 102, occurrence_ref: Ecto.UUID.generate()}
    assert {1, _} = Repo.insert_all(Receipt, [other])

    assert {1, _} =
             Repo.update_all(
               from(r in Receipt,
                 where: r.instance_id == ^ctx.edge.id and r.scope_ref == 101
               ),
               set: [revoked_at: ctx.receipt.occurred_at]
             )

    assert {1, _} = Repo.delete_all(from(row in Relation, where: row.id == ^ctx.edge.id))
    assert Repo.get_by!(Receipt, instance_id: ctx.edge.id, scope_ref: 101).revoked_at
    assert is_nil(Repo.get_by!(Receipt, instance_id: ctx.edge.id, scope_ref: 102).revoked_at)
  end

  test "非法范围、示意发生和错误评论身份均被拒绝", ctx do
    receipt = ctx.receipt
    reject(Receipt, %{receipt | scope_ref: 0}, :check_violation)
    reject(Receipt, %{receipt | scope_type: :shared, scope_ref: 0}, :check_violation)
    reject(Receipt, %{receipt | occurrence_ref: "publication/p1"}, :check_violation)

    reject(
      Receipt,
      %{receipt | occurrence_ref: String.upcase(receipt.occurrence_ref)},
      :check_violation
    )

    comment = %{
      receipt
      | source_type: :comment,
        source_ref: "123",
        selection_ref: "1",
        occurrence_type: :comment,
        occurrence_ref: "123"
    }

    reject(Receipt, %{comment | occurrence_ref: "124"}, :check_violation)
    reject(Receipt, %{comment | source_ref: "0123", occurrence_ref: "0123"}, :check_violation)
    assert {1, _} = Repo.insert_all(Receipt, [comment])
  end

  defp reject(schema, row, code) do
    error =
      assert_raise Postgrex.Error, fn -> Repo.insert_all(schema, [row], mode: :savepoint) end

    assert error.postgres.code == code
  end
end
