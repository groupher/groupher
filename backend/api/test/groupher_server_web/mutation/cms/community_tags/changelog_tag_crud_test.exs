defmodule GroupherServer.Test.Mutation.CMS.ArticleBindingTags.ChangelogTagCRUD do
  @moduledoc false

  use GroupherServer.TestMate

  alias Accounts.Profiles.ErrorCat, as: ProfileErrorCat
  alias CMS.Gate.PassportAccess.ErrorCat, as: PassportErrorCat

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
    test "create tag with valid attrs, has default CHANGELOG thread and default changelogs",
         ~m(community user)a do
      {:ok, group} =
        CMS.Communities.create_tag_group(
          community,
          :changelog,
          %{title: "awesome"},
          user,
          Ecto.UUID.generate()
        )

      variables = %{
        title: "tag title",
        slug: "tag-slug",
        community: community.slug,
        thread: "CHANGELOG",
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
      assert found.thread == :changelog
      assert found.group_id == group.id
      assert created["group"] == "awesome"
      assert belong_community["slug"] == community.slug
    end

    test "create tag with extra", ~m(community user)a do
      {:ok, group} =
        CMS.Communities.create_tag_group(
          community,
          :changelog,
          %{title: "awesome"},
          user,
          Ecto.UUID.generate()
        )

      variables = %{
        title: "tag title",
        slug: "tag",
        community: community.slug,
        thread: "CHANGELOG",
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
          :changelog,
          %{title: "awesome"},
          user,
          Ecto.UUID.generate()
        )

      variables = %{
        title: "tag title",
        slug: "tag",
        community: community.slug,
        thread: "CHANGELOG",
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

    @update_tag_query S.CommunityTag.m(:update_community_tag)
    test "auth user can update a tag", ~m(community_tag_attrs community user)a do
      {:ok, community_tag} =
        CMS.Communities.create_tag(
          community,
          :changelog,
          community_tag_attrs,
          user,
          Ecto.UUID.generate()
        )

      variables = %{
        id: community_tag.id,
        color: "YELLOW",
        title: "new title",
        slug: "new-title",
        community: community.slug,
        extra: ["newMenuID"],
        marker: %{type: "ICON", provider: "lucide", name: "tag", src: "/icons/lucide/tag.svg"},
        thread: "CHANGELOG"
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
      assert updated["extra"] == ["newMenuID"]

      assert updated["marker"] == %{
               "type" => "ICON",
               "provider" => "lucide",
               "name" => "tag",
               "src" => "/icons/lucide/tag.svg",
               "unified" => nil
             }
    end

    @delete_tag_query S.CommunityTag.m(:delete_community_tag)
    test "auth user can delete tag", ~m(community_tag_attrs community user)a do
      {:ok, community_tag} =
        CMS.Communities.create_tag(
          community,
          :changelog,
          community_tag_attrs,
          user,
          Ecto.UUID.generate()
        )

      variables = %{id: community_tag.id, community: community.slug, thread: "CHANGELOG"}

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
          :changelog,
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
  end
end
