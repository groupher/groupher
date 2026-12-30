defmodule GroupherServer.TestWeb.Query.CMS.CommunityTrashTest do
  @moduledoc "GraphQL acceptance for Community Article Trash read boundaries."

  use GroupherServer.TestMate, async: false

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.CMS
  alias CMS.Model.{CommunityAdmin, DocsTrashedTreeNode, TrashAction}
  alias GroupherServerWeb.Schema

  @doc_trash """
  query CommunityDocTrash($ref: String!, $collectionId: ID!, $id: ID!, $revision: String) {
    communityArticleTrash(communityRef: $ref, collectionId: $collectionId, thread: DOC, id: $id) {
      id
      recordRevision
      ... on CommunityDocTreeTrashItem {
        pagedMembers(recordRevision: $revision) {
          entries { id }
          pageInfo {
            ... on OffsetPageInfo { totalCount }
          }
        }
      }
    }
  }
  """

  @ordinary_trash """
  query CommunityOrdinaryTrash($ref: String!, $id: ID!) {
    communityArticleTrash(communityRef: $ref, thread: POST, id: $id) {
      id
    }
  }
  """

  @page """
  query CommunityOrdinaryTrashItems($ref: String!) {
    communityArticleTrashItems(communityRef: $ref, thread: POST) {
      entries { id }
    }
  }
  """

  test "doc trash keeps permission, explicit revision and cross-community errors distinct" do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, owner} = db_insert(:user)
      {:ok, community} = mock_community(owner)
      {:ok, actor} = db_insert(:user)
      {:ok, unauthorized} = db_insert(:user)
      grant_trash_read(community, actor)

      {:ok, community} = CMS.Docs.Collections.ensure_default(community)
      {:ok, queue} = Repo.transact(fn -> CMS.DocTree.Publish.Queue.lock_or_create(community) end)

      action = insert_trash_action(community, owner)

      {:ok, _} =
        %DocsTrashedTreeNode{}
        |> DocsTrashedTreeNode.changeset(%{
          trash_action_id: action.id,
          community_id: community.id,
          collection_id: community.docs_collection_id,
          node_id: "trash-root",
          type: :group,
          draft_snapshot: %{
            "title" => "Deleted group",
            "parent_node_id" => nil,
            "index" => 0
          },
          deleted_at: action.deleted_at
        })
        |> Repo.insert()

      variables = %{
        "ref" => community.slug,
        "collectionId" => community.docs_collection_id,
        "id" => action.hash_id
      }

      assert {:ok, %{data: %{"communityArticleTrash" => %{"recordRevision" => revision}}}} =
               Absinthe.run(@doc_trash, Schema, variables: variables, context: %{cur_user: actor})

      assert is_binary(revision)

      assert {:ok, %{errors: [%{extensions: %{code: 4601}} | _]}} =
               Absinthe.run(@doc_trash, Schema,
                 variables: variables,
                 context: %{cur_user: unauthorized}
               )

      Repo.update!(Ecto.Changeset.change(queue, queue_revision: queue.queue_revision + 1))

      assert {:ok, %{errors: [%{extensions: %{code: 4569}} | _]}} =
               Absinthe.run(@doc_trash, Schema,
                 variables: Map.put(variables, "revision", revision),
                 context: %{cur_user: actor}
               )

      assert {:ok, %{data: %{"communityArticleTrash" => %{"id" => _}}}} =
               Absinthe.run(@doc_trash, Schema, variables: variables, context: %{cur_user: actor})
    end)
  end

  test "ordinary trash read maps authorization and binding failures separately" do
    {site_a, article_a, _, owner_a} = mock_article(:post)
    {:ok, actor} = db_insert(:user)
    grant_trash_read(site_a, actor)
    {:ok, unauthorized} = db_insert(:user)

    {site_b, article_b, _, owner_b} = mock_article(:post)

    assert {:ok, b_trash} =
             CMS.hide_community_trash(
               site_b.slug,
               :post,
               article_b.id,
               owner_b,
               Ecto.UUID.generate()
             )

    assert {:ok, a_trash} =
             CMS.hide_community_trash(
               site_a.slug,
               :post,
               article_a.id,
               owner_a,
               Ecto.UUID.generate()
             )

    assert {:ok, %{errors: [%{extensions: %{code: 6020}} | _]}} =
             Absinthe.run(@ordinary_trash, Schema,
               variables: %{"ref" => site_a.slug, "id" => b_trash.id},
               context: %{cur_user: actor}
             )

    assert {:ok, %{data: %{"communityArticleTrash" => %{"id" => id}}}} =
             Absinthe.run(@ordinary_trash, Schema,
               variables: %{"ref" => site_a.slug, "id" => a_trash.id},
               context: %{cur_user: actor}
             )

    assert id == a_trash.id

    assert {:ok, %{errors: [%{extensions: %{code: 4616}} | _]}} =
             Absinthe.run(@page, Schema,
               variables: %{"ref" => site_a.slug},
               context: %{cur_user: unauthorized}
             )
  end

  defp insert_trash_action(community, owner) do
    deleted_at = DateTime.utc_now(:second)

    %TrashAction{}
    |> TrashAction.changeset(%{
      community_id: community.id,
      actor_id: owner.id,
      root_type: "doc_tree_node",
      root_ref: "trash-root",
      deleted_at: deleted_at,
      scheduled_permanent_deletion_at: DateTime.add(deleted_at, 30, :day)
    })
    |> Repo.insert!()
  end

  defp grant_trash_read(community, actor) do
    {:ok, _} =
      %CommunityAdmin{}
      |> CommunityAdmin.changeset(%{
        user_id: actor.id,
        community_id: community.id,
        joined_at: DateTime.utc_now(:second),
        permissions: %{"community.article.trash.read" => true}
      })
      |> Repo.insert()
  end
end
