defmodule GroupherServer.Test.Subs.PostResourceSource do
  @moduledoc """
  核对公开 Post 的真实评论和解答变化来源。只验证来源，不启用订阅投递。
  """

  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.{Activity, CMS, Repo}
  alias Activity.Model.PostLog
  alias CMS.Model.{BindingInstance, CommandReceipt, CommentLifecycle}
  alias CMS.Outbox.Event

  setup do
    {community, post, _, actor} = mock_article(:post, preload: [author: :user])
    {:ok, _} = CMS.Articles.set_cat(post.id, CMS.Artiment.Const.cat_map().qa, actor, community.id)
    %{community: community, post: post, actor: actor}
  end

  test "同一 Post 两条新评论各有原操作，重放只返回原评论，删除后原可见性失效", f do
    first_id = Ecto.UUID.generate()
    first = create(f, first_id, "first")
    assert create(f, first_id, "first").id == first.id
    second_id = Ecto.UUID.generate()
    second = create(f, second_id, "second")
    refute first.id == second.id

    original = source(f, first, first_id)
    latest = source(f, second, second_id)
    refute original.operation_ref == latest.operation_ref
    assert original.data["binding_id"] == latest.data["binding_id"]
    assert {:ok, _} = CMS.Comments.delete_comment(first, f.actor, Ecto.UUID.generate())
    refute Repo.get_by!(CommentLifecycle, comment_id: first.id).state == :visible
    assert Repo.get_by!(CommentLifecycle, comment_id: second.id).state == :visible
    assert source(f, first, first_id).id == original.id
  end

  test "解答变化按实际 Activity 计次，回执重放及无变化命令不产生新发生", f do
    first = create(f, Ecto.UUID.generate(), "first")
    second = create(f, Ecto.UUID.generate(), "second")
    command = Ecto.UUID.generate()
    accepted = change(f, first, command, :accept_solution, :solution_accepted)
    assert change(f, first, command, :accept_solution, :solution_accepted).id == accepted.id
    change(f, first, Ecto.UUID.generate(), :accept_solution, nil)
    change(f, second, Ecto.UUID.generate(), :accept_solution, :solution_replaced)
    change(f, second, Ecto.UUID.generate(), :revoke_solution, :solution_revoked)
    change(f, second, Ecto.UUID.generate(), :revoke_solution, nil)
    again = change(f, first, Ecto.UUID.generate(), :accept_solution, :solution_accepted)
    refute again.operation_ref == accepted.operation_ref
  end

  defp create(f, command, text) do
    assert {:ok, comment} =
             CMS.Comments.create_comment(
               f.community,
               :post,
               article_inner_id(f.post, f.community),
               mock_comment(text),
               f.actor,
               command
             )

    comment
  end

  defp source(f, comment, command) do
    receipt = Repo.get_by!(CommandReceipt, command_id: command)

    event =
      Repo.get_by!(Event, operation_ref: receipt.operation_ref, event: "comment.post_created")

    assert event.resource_id == f.post.id
    assert event.data["comment_id"] == comment.id
    assert event.data["actor_id"] == f.actor.id
    assert event.data["community_id"] == f.community.id
    assert {:ok, _} = CMS.Comments.PostCreated.payload_projection(event.data)

    assert Repo.one!(
             from(i in BindingInstance,
               where: i.article_id == ^f.post.id and i.community_id == ^f.community.id,
               where: i.physical_binding_id == ^event.data["binding_id"] and is_nil(i.closed_at)
             )
           )

    event
  end

  defp change(f, comment, command, action, expected) do
    assert {:ok, _} = apply(CMS.Comments, action, [comment, f.actor, command])
    receipt = Repo.get_by!(CommandReceipt, command_id: command)
    log = Repo.get_by(PostLog, operation_ref: receipt.operation_ref, article_id: f.post.id)

    if expected do
      assert log.action == expected
      assert log.community_id == f.community.id
      log
    else
      assert is_nil(log)
    end
  end
end
