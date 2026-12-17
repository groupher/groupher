defmodule GroupherServer.Test.Mutation.CMS.ArticleBindingTags.PostTagCRUD do
  @moduledoc false

  use GroupherServer.TestMate

  alias Accounts.Profiles.ErrorCat, as: ProfileErrorCat
  alias CMS.Gate.PassportAccess.ErrorCat, as: PassportErrorCat
  alias CMS.Communities.ErrorCat, as: CommunityErrorCat

  alias GroupherServer.CMS
  alias CMS.Model.CommunityTag

  setup do
    {:ok, user} = db_insert(:user)
    community_attrs = mock_attrs(:community)
    {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

    community_tag_attrs = mock_attrs(:community_tag)

    user_conn = simu_conn(:user)
    guest_conn = simu_conn(:guest)

    {:ok, ~m(user_conn guest_conn community user community_tag_attrs)a}
  end

  describe "[mutation cms tag]" do
    @create_tag_query S.CommunityTag.m(:create_community_tag)
    test "create tag with valid attrs, has default POST thread and default posts",
         ~m(community user)a do
      {:ok, group} =
        CMS.Communities.create_tag_group(
          community,
          :post,
          %{title: "awesome"},
          user,
          Ecto.UUID.generate()
        )

      variables = %{
        title: "tag title",
        slug: "tag-raw",
        community: community.slug,
        thread: "POST",
        color: "GREEN",
        groupId: group.id
      }

      passport_rules = %{
        global: %{is_root: false, permissions: %{}},
        communities: %{community.title => %{permissions: %{"community_tag.create" => true}}},
        community_permissions: %{}
      }

      rule_conn = simu_conn(:user, passport: passport_rules)

      created = rule_conn |> gq_mutation(@create_tag_query, variables)

      belong_community = created["community"]

      {:ok, found} = CommunityTag |> ORM.find(created["id"])

      assert created["id"] == to_string(found.id)
      assert found.thread == :post
      assert found.group_id == group.id
      assert created["group"] == "awesome"
      assert created["groupId"] == to_string(group.id)
      assert belong_community["slug"] == community.slug
    end

    test "create tag with extra", ~m(community user)a do
      {:ok, group} =
        CMS.Communities.create_tag_group(
          community,
          :post,
          %{title: "awesome"},
          user,
          Ecto.UUID.generate()
        )

      variables = %{
        title: "tag title",
        slug: "tag",
        community: community.slug,
        thread: "POST",
        color: "GREEN",
        groupId: group.id,
        extra: ["menuID", "menuID2"]
      }

      passport_rules = %{
        global: %{is_root: false, permissions: %{}},
        communities: %{community.title => %{permissions: %{"community_tag.create" => true}}},
        community_permissions: %{}
      }

      rule_conn = simu_conn(:user, passport: passport_rules)

      created = rule_conn |> gq_mutation(@create_tag_query, variables)

      assert created["extra"] == ["menuID", "menuID2"]
    end

    test "unauth user create tag fails", ~m(community user_conn guest_conn user)a do
      {:ok, group} =
        CMS.Communities.create_tag_group(
          community,
          :post,
          %{title: "awesome"},
          user,
          Ecto.UUID.generate()
        )

      variables = %{
        title: "tag title",
        slug: "tag",
        community: community.slug,
        thread: "POST",
        color: "GREEN",
        groupId: group.id
      }

      rule_conn =
        simu_conn(:user,
          passport: %{
            global: %{is_root: false, permissions: %{}},
            communities: %{},
            community_permissions: %{}
          }
        )

      assert user_conn
             |> mutation_error?(
               @create_tag_query,
               variables,
               ErrorCat.code(PassportErrorCat.permission_denied())
             )

      assert guest_conn
             |> mutation_error?(
               @create_tag_query,
               variables,
               ErrorCat.code(ProfileErrorCat.account_login())
             )

      assert rule_conn
             |> mutation_error?(
               @create_tag_query,
               variables,
               ErrorCat.code(PassportErrorCat.permission_denied())
             )
    end

    @update_tag_query S.CommunityTag.m(:update_community_tag_2)
    test "auth user can update a tag", ~m(community_tag_attrs community user)a do
      {:ok, community_tag} =
        CMS.Communities.create_tag(
          community,
          :post,
          community_tag_attrs,
          user,
          Ecto.UUID.generate()
        )

      {:ok, new_group} =
        CMS.Communities.create_tag_group(
          community,
          :post,
          %{title: "new group"},
          user,
          Ecto.UUID.generate()
        )

      variables = %{
        id: community_tag.id,
        color: "YELLOW",
        title: "new title",
        desc: "this tag is awesome",
        slug: "new-title",
        community: community.slug,
        groupId: new_group.id,
        extra: ["newMenuID"],
        marker: %{type: "ICON", provider: "lucide", name: "tag", src: "/icons/lucide/tag.svg"}
      }

      passport_rules = %{
        global: %{is_root: false, permissions: %{}},
        communities: %{community.title => %{permissions: %{"community_tag.update" => true}}},
        community_permissions: %{}
      }

      rule_conn = simu_conn(:user, passport: passport_rules)

      updated = rule_conn |> gq_mutation(@update_tag_query, variables)

      assert updated["color"] == "YELLOW"
      assert updated["title"] == "new title"
      assert updated["desc"] == "this tag is awesome"
      assert updated["group"] == "new group"
      assert updated["groupId"] == to_string(new_group.id)
      assert updated["extra"] == ["newMenuID"]

      assert updated["marker"] == %{
               "type" => "ICON",
               "provider" => "lucide",
               "name" => "tag",
               "src" => "/icons/lucide/tag.svg",
               "unified" => nil
             }
    end

    test "auth user can update a tag with markdown note longer than varchar default",
         ~m(community_tag_attrs community user)a do
      {:ok, community_tag} =
        CMS.Communities.create_tag(
          community,
          :post,
          community_tag_attrs,
          user,
          Ecto.UUID.generate()
        )

      long_desc = String.duplicate("长标签说明，支持 Markdown 内容。\n\n", 20)

      variables = %{
        id: community_tag.id,
        desc: long_desc,
        community: community.slug
      }

      passport_rules = %{
        global: %{is_root: false, permissions: %{}},
        communities: %{community.title => %{permissions: %{"community_tag.update" => true}}},
        community_permissions: %{}
      }

      rule_conn = simu_conn(:user, passport: passport_rules)

      updated = rule_conn |> gq_mutation(@update_tag_query, variables)

      assert updated["desc"] == long_desc
    end

    test "auth user cannot move a tag to a group in another community",
         ~m(community_tag_attrs community user)a do
      {:ok, other_community} = mock_community(user)

      {:ok, other_group} =
        CMS.Communities.create_tag_group(
          other_community,
          :post,
          %{title: "other"},
          user,
          Ecto.UUID.generate()
        )

      {:ok, community_tag} =
        CMS.Communities.create_tag(
          community,
          :post,
          community_tag_attrs,
          user,
          Ecto.UUID.generate()
        )

      variables = %{
        id: community_tag.id,
        community: community.slug,
        groupId: other_group.id
      }

      passport_rules = %{
        global: %{is_root: false, permissions: %{}},
        communities: %{community.title => %{permissions: %{"community_tag.update" => true}}},
        community_permissions: %{}
      }

      rule_conn = simu_conn(:user, passport: passport_rules)

      assert rule_conn
             |> mutation_error?(
               @update_tag_query,
               variables,
               ErrorCat.code(CommunityErrorCat.invalid_domain_tag())
             )
    end

    @delete_tag_query S.CommunityTag.m(:delete_community_tag_2)
    test "auth user can delete tag", ~m(community_tag_attrs community user)a do
      {:ok, community_tag} =
        CMS.Communities.create_tag(
          community,
          :post,
          community_tag_attrs,
          user,
          Ecto.UUID.generate()
        )

      variables = %{id: community_tag.id, community: community.slug}

      rule_conn =
        simu_conn(:user,
          passport: %{
            global: %{is_root: false, permissions: %{}},
            communities: %{community.title => %{permissions: %{"community_tag.delete" => true}}},
            community_permissions: %{}
          }
        )

      deleted = rule_conn |> gq_mutation(@delete_tag_query, variables)

      assert deleted["id"] == to_string(community_tag.id)
    end

    test "unauth user delete tag fails",
         ~m(community_tag_attrs community user_conn guest_conn user)a do
      {:ok, community_tag} =
        CMS.Communities.create_tag(
          community,
          :post,
          community_tag_attrs,
          user,
          Ecto.UUID.generate()
        )

      variables = %{id: community_tag.id, community: community.slug}

      rule_conn =
        simu_conn(:user,
          passport: %{
            global: %{is_root: false, permissions: %{}},
            communities: %{},
            community_permissions: %{}
          }
        )

      assert user_conn
             |> mutation_error?(
               @delete_tag_query,
               variables,
               ErrorCat.code(PassportErrorCat.permission_denied())
             )

      assert guest_conn
             |> mutation_error?(
               @delete_tag_query,
               variables,
               ErrorCat.code(ProfileErrorCat.account_login())
             )

      assert rule_conn
             |> mutation_error?(
               @delete_tag_query,
               variables,
               ErrorCat.code(PassportErrorCat.permission_denied())
             )
    end

    @update_group_query S.CommunityTag.m(:update_community_tag_group)
    test "auth user cannot update a group in another community", ~m(community user)a do
      {:ok, other_community} = mock_community(user)

      {:ok, other_group} =
        CMS.Communities.create_tag_group(
          other_community,
          :post,
          %{title: "other"},
          user,
          Ecto.UUID.generate()
        )

      variables = %{
        id: other_group.id,
        community: community.slug,
        title: "renamed",
        thread: "POST"
      }

      passport_rules = %{
        global: %{is_root: false, permissions: %{}},
        communities: %{community.title => %{permissions: %{"community_tag.update" => true}}},
        community_permissions: %{}
      }

      rule_conn = simu_conn(:user, passport: passport_rules)

      assert rule_conn
             |> mutation_error?(
               @update_group_query,
               variables,
               ErrorCat.code(CommunityErrorCat.invalid_domain_tag())
             )
    end

    @delete_group_query S.CommunityTag.m(:delete_community_tag_group)
    test "auth user cannot delete a group in another community", ~m(community user)a do
      {:ok, other_community} = mock_community(user)

      {:ok, other_group} =
        CMS.Communities.create_tag_group(
          other_community,
          :post,
          %{title: "other"},
          user,
          Ecto.UUID.generate()
        )

      variables = %{
        id: other_group.id,
        community: community.slug,
        thread: "POST"
      }

      passport_rules = %{
        global: %{is_root: false, permissions: %{}},
        communities: %{community.title => %{permissions: %{"community_tag.delete" => true}}},
        community_permissions: %{}
      }

      rule_conn = simu_conn(:user, passport: passport_rules)

      assert rule_conn
             |> mutation_error?(
               @delete_group_query,
               variables,
               ErrorCat.code(CommunityErrorCat.invalid_domain_tag())
             )
    end
  end
end
