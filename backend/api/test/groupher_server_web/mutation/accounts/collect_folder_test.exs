defmodule GroupherServer.Test.Mutation.Accounts.CollectFolder do
  @moduledoc false
  use GroupherServer.TestMate

  alias GroupherServer.{Accounts, CMS}
  alias Accounts.Model.CollectFolder
  alias Accounts.Profiles.ErrorCat
  alias CMS.Model.{ArticleCollect, CommandReceipt}

  setup do
    {community, post, _, user} = mock_article(:post)
    {_, blog, _, _} = mock_article(:blog, community, user)

    user_conn = simu_conn(:user, user)
    guest_conn = simu_conn(:guest)

    {:ok, ~m(user_conn guest_conn user community post blog)a}
  end

  describe "[Accounts CollectFolder CRUD]" do
    @query S.Collect.m(:create_collect_folder)
    test "login user can create collect folder", ~m(user_conn)a do
      variables = %{title: "test folder", desc: "cool folder"}
      created = user_conn |> gq_mutation(@query, variables)
      {:ok, found} = CollectFolder |> ORM.find(created |> Map.get("id"))

      assert created |> Map.get("id") == to_string(found.id)
      assert created["lastUpdated"] != nil
    end

    test "login user can create private collect folder", ~m(user_conn)a do
      variables = %{title: "test folder", desc: "cool folder", private: true}
      created = user_conn |> gq_mutation(@query, variables)
      {:ok, found} = CollectFolder |> ORM.find(created |> Map.get("id"))

      assert created |> Map.get("id") == to_string(found.id)
      assert created |> Map.get("private")
    end

    test "unauth user create category fails", ~m(guest_conn)a do
      variables = %{title: "test folder"}

      assert guest_conn
             |> mutation_error?(
               @query,
               variables,
               ErrorCat.code(ErrorCat.account_login())
             )
    end

    @query S.Collect.m(:update_collect_folder)
    test "login user can update own collect folder", ~m(user_conn user)a do
      args = %{title: "folder_title", private: false}
      {:ok, folder} = Accounts.CollectFolders.create(args, user)

      variables = %{id: folder.id, title: "new title", desc: "new desc", private: true}
      updated = user_conn |> gq_mutation(@query, variables)

      assert updated["desc"] == "new desc"
      assert updated["private"] == true
      assert updated["title"] == "new title"
      assert updated["lastUpdated"] != nil
    end

    @query S.Collect.m(:delete_collect_folder)
    test "login user can delete own collect folder", ~m(user_conn user)a do
      args = %{title: "folder_title", private: false}
      {:ok, folder} = Accounts.CollectFolders.create(args, user)

      variables = %{id: folder.id}
      user_conn |> gq_mutation(@query, variables)
      assert {:error, _} = CollectFolder |> ORM.find(folder.id)
    end
  end

  describe "[Accounts CollectFolder add/remove]" do
    @query S.Collect.m(:add_to_collect)
    @meta %{
      "hasPost" => false,
      "hasBlog" => false,
      "postCount" => 0,
      "blogCount" => 0
    }
    test "user can add a post to collect folder", ~m(user user_conn community post)a do
      args = %{title: "folder_title", private: false}
      {:ok, folder} = Accounts.CollectFolders.create(args, user)

      variables = %{
        article: %{
          inner_id: article_inner_id(post, community),
          community: community.slug,
          thread: "POST"
        },
        folderId: folder.id
      }

      payload = user_conn |> gq_mutation(@query, variables)
      folder = payload["folder"]

      assert folder["totalCount"] == 1
      assert folder["lastUpdated"] != nil

      assert folder["meta"] == @meta |> Map.merge(%{"hasPost" => true, "postCount" => 1})
      assert payload["articleStats"]["collectsCount"] == 0
      assert payload["interactionState"]["viewerHasCollected"]

      {:ok, article_collect} =
        ArticleCollect |> ORM.find_by(%{article_id: post.id, user_id: user.id})

      folder_in_article_collect = article_collect.collect_folders |> List.first()

      assert folder_in_article_collect.meta.has_post
      assert folder_in_article_collect.meta.post_count == 1
    end

    test "user can add a blog to collect folder", ~m(user user_conn community blog)a do
      args = %{title: "folder_title", private: false}
      {:ok, folder} = Accounts.CollectFolders.create(args, user)

      variables = %{
        article: %{
          inner_id: article_inner_id(blog, community),
          community: community.slug,
          thread: "BLOG"
        },
        folderId: folder.id
      }

      payload = user_conn |> gq_mutation(@query, variables)
      folder = payload["folder"]

      assert folder["totalCount"] == 1
      assert folder["lastUpdated"] != nil

      assert folder["meta"] == @meta |> Map.merge(%{"hasBlog" => true, "blogCount" => 1})
      assert payload["articleStats"]["collectsCount"] == 0
      assert payload["interactionState"]["viewerHasCollected"]

      {:ok, article_collect} =
        ArticleCollect |> ORM.find_by(%{article_id: blog.id, user_id: user.id})

      folder_in_article_collect = article_collect.collect_folders |> List.first()

      assert folder_in_article_collect.meta.has_blog
      assert folder_in_article_collect.meta.blog_count == 1
    end

    test "mixed Article folder counters preserve unrelated threads",
         ~m(user user_conn community post blog)a do
      {:ok, folder} = Accounts.CollectFolders.create(%{title: "mixed folder"}, user)

      post_vars = %{
        article: %{
          inner_id: article_inner_id(post, community),
          community: community.slug,
          thread: "POST"
        },
        folderId: folder.id,
        commandId: Ecto.UUID.generate()
      }

      blog_vars = %{
        article: %{
          inner_id: article_inner_id(blog, community),
          community: community.slug,
          thread: "BLOG"
        },
        folderId: folder.id,
        commandId: Ecto.UUID.generate()
      }

      assert gq_mutation(user_conn, @query, post_vars)["folder"]["totalCount"] == 1
      result = gq_mutation(user_conn, @query, blog_vars)["folder"]
      assert result["totalCount"] == 2
      assert result["meta"]["postCount"] == 1
      assert result["meta"]["blogCount"] == 1

      result =
        gq_mutation(user_conn, S.Collect.m(:remove_from_collect), %{
          post_vars
          | commandId: Ecto.UUID.generate()
        })["folder"]

      assert result["totalCount"] == 1
      assert result["meta"]["postCount"] == 0
      assert result["meta"]["blogCount"] == 1
    end

    test "command id replay returns the current committed collect state",
         ~m(user user_conn community post)a do
      {:ok, folder} = Accounts.CollectFolders.create(%{title: "folder_title"}, user)
      command_id = Ecto.UUID.generate()

      variables = %{
        article: %{
          inner_id: article_inner_id(post, community),
          community: community.slug,
          thread: "POST"
        },
        folderId: folder.id,
        commandId: command_id
      }

      first = user_conn |> gq_mutation(@query, variables)

      receipt =
        Repo.get_by!(CommandReceipt, initiator_key: to_string(user.id), command_id: command_id)

      assert %{"data" => data} = receipt.confirmation

      assert data == %{
               "article_id" => post.id,
               "folder_id" => to_string(folder.id),
               "operation" => "add",
               "total_count" => 1
             }

      replay = user_conn |> gq_mutation(@query, variables)

      assert replay == first
      assert first["commandId"] == command_id
      assert replay["commandId"] == command_id
      assert replay["folder"]["totalCount"] == 1
      assert replay["articleStats"]["collectsCount"] == 0

      assert replay["articleStats"]["interactionRevision"] ==
               first["articleStats"]["interactionRevision"]

      assert replay["interactionState"]["viewerHasCollected"]
    end

    @query S.Collect.m(:remove_from_collect)
    test "user can remove a post from collect folder", ~m(user user_conn community post)a do
      args = %{title: "folder_title", private: false}
      {:ok, folder} = Accounts.CollectFolders.create(args, user)
      {:ok, _folder} = Accounts.CollectFolders.add(post, folder.id, user)

      variables = %{
        article: %{
          inner_id: article_inner_id(post, community),
          community: community.slug,
          thread: "POST"
        },
        folderId: folder.id
      }

      result = user_conn |> gq_mutation(@query, variables)

      assert result["folder"]["meta"] == @meta
      assert result["folder"]["totalCount"] == 0
      assert result["articleStats"]["collectsCount"] == 0
      refute result["interactionState"]["viewerHasCollected"]
    end

    test "user can remove a blog from collect folder", ~m(user user_conn community blog)a do
      args = %{title: "folder_title", private: false}
      {:ok, folder} = Accounts.CollectFolders.create(args, user)
      {:ok, _folder} = Accounts.CollectFolders.add(blog, folder.id, user)

      variables = %{
        article: %{
          inner_id: article_inner_id(blog, community),
          community: community.slug,
          thread: "BLOG"
        },
        folderId: folder.id
      }

      result = user_conn |> gq_mutation(@query, variables)

      assert result["folder"]["meta"] == @meta
      assert result["folder"]["totalCount"] == 0
      assert result["articleStats"]["collectsCount"] == 0
      refute result["interactionState"]["viewerHasCollected"]
    end

    test "remove command replay returns the same committed collect state",
         ~m(user user_conn community post)a do
      {:ok, folder} = Accounts.CollectFolders.create(%{title: "folder_title"}, user)
      {:ok, _folder} = Accounts.CollectFolders.add(post, folder.id, user)

      variables = %{
        article: %{
          inner_id: article_inner_id(post, community),
          community: community.slug,
          thread: "POST"
        },
        folderId: folder.id,
        commandId: Ecto.UUID.generate()
      }

      first = user_conn |> gq_mutation(@query, variables)
      replay = user_conn |> gq_mutation(@query, variables)

      assert replay == first
      assert replay["commandId"] == variables.commandId
      assert replay["folder"]["totalCount"] == 0
      assert replay["articleStats"]["collectsCount"] == 0
      refute replay["interactionState"]["viewerHasCollected"]
    end
  end
end
