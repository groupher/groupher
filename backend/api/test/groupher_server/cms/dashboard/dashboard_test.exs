defmodule GroupherServer.Test.CMS.Dashboard do
  @moduledoc false

  use GroupherServer.TestMate

  alias GroupherServer.CMS
  alias CMS.Model.CommunityDashboard

  @default_dashboard CommunityDashboard.default()

  setup do
    {:ok, user} = db_insert(:user)
    {:ok, community} = mock_community(user)

    community_attrs = mock_attrs(:community) |> Map.merge(%{user: user})

    {:ok, ~m(user community  community_attrs)a}
  end

  describe "[community pagi mode]" do
    test "updates one preference for all surfaces and invalidates the cached policy", %{
      community: community,
      user: user
    } do
      alias CMS.Dashboard.PagiMode

      assert {:ok, %{config: %{revision: 0, api: :offset}}} =
               PagiMode.for_community(community.slug)

      args = %{mode: :infinite_scroll, mobile_mode: :infinite_scroll, expected_revision: 0}

      assert {:ok, dashboard} =
               CMS.Dashboard.update(community, :pagi_mode, args, user, Ecto.UUID.generate())

      assert dashboard.pagi_mode == :infinite_scroll
      assert dashboard.pagi_mobile_mode == :infinite_scroll
      assert dashboard.pagi_revision == 1

      assert {:ok, %{mode: :infinite_scroll, config: %{revision: 1, api: :cursor}}} =
               PagiMode.for_community(community.slug)

      assert %CMS.Outbox.Event{} =
               Repo.one!(
                 from(event in CMS.Outbox.Event,
                   where:
                     event.resource_id == ^to_string(community.id) and
                       event.event == "community.pagi_mode_changed",
                   limit: 1
                 )
               )

      assert {:error, %ErrorCat.Error{reason: :config_mismatch}} =
               CMS.Dashboard.update(community, :pagi_mode, args, user, Ecto.UUID.generate())

      {:ok, stored} = ORM.find_by(CommunityDashboard, community_id: community.id)
      assert stored.pagi_mode == :infinite_scroll
      assert stored.pagi_revision == 1
    end
  end

  test "malformed community preference writes are rejected without changing its revision", %{
    community: community,
    user: user
  } do
    assert {:error, _} =
             CMS.Dashboard.update(
               community,
               :pagi_mode,
               %{mode: :page},
               user,
               Ecto.UUID.generate()
             )

    assert {:ok, %{config: %{revision: 0}}} = CMS.Dashboard.PagiMode.for_community(community.slug)
  end

  test "mobile-only changes are atomic, validated and revision protected", %{
    community: community,
    user: user
  } do
    args = %{mode: :page, mobile_mode: :load_more, expected_revision: 0}

    assert {:ok, dashboard} =
             CMS.Dashboard.update(community, :pagi_mode, args, user, Ecto.UUID.generate())

    assert dashboard.pagi_mode == :page
    assert dashboard.pagi_mobile_mode == :load_more
    assert dashboard.pagi_revision == 1

    assert {:error, _} =
             CMS.Dashboard.update(
               community,
               :pagi_mode,
               %{args | mode: :infinite_scroll, mobile_mode: :invalid, expected_revision: 1},
               user,
               Ecto.UUID.generate()
             )

    assert {:error, _} =
             CMS.Dashboard.update(community, :pagi_mode, args, user, Ecto.UUID.generate())

    {:ok, stored} = ORM.find_by(CommunityDashboard, community_id: community.id)
    assert stored.pagi_mode == :page
    assert stored.pagi_mobile_mode == :load_more
    assert stored.pagi_revision == 1
  end

  describe "[community dashboard base info]" do
    test "updates content shadow as an ordinary dashboard boolean field", ~m(community user)a do
      assert {:ok, _dashboard} =
               CMS.Dashboard.update(community, :content_shadow, true, user, Ecto.UUID.generate())

      assert {:ok, _dashboard} =
               CMS.Dashboard.update(community, :content_shadow, false, user, Ecto.UUID.generate())

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)

      assert find_community.dashboard.content_shadow == false
    end

    test "created community should have default dashboard.", ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())
      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)

      assert find_community.dashboard.base_info.homepage == @default_dashboard.base_info.homepage

      assert find_community.dashboard.layout.kanban_bg_colors ==
               @default_dashboard.layout.kanban_bg_colors

      assert find_community.dashboard.layout.kanban_boards ==
               @default_dashboard.layout.kanban_boards
    end

    test "read a exist community should have default dashboard field", ~m(community)a do
      {:ok, community} = CMS.Communities.fetch(community.slug)

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)

      assert not is_nil(find_community.dashboard)
    end

    test "update with malformed dashboard payload rejects the invalid section",
         ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      assert {:error, %ErrorCat.Error{reason: :invalid_dsb_section}} =
               CMS.Dashboard.update(community, %{}, user, Ecto.UUID.generate())
    end

    test "can update base info in community dashboard", ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :base_info,
          %{
            homepage: "https://groupher.com",
            slug: "groupher"
          },
          user,
          Ecto.UUID.generate()
        )

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)

      assert find_community.dashboard.base_info.homepage == "https://groupher.com"
      assert find_community.dashboard.base_info.slug == "groupher"
    end

    test "update base info should update community's related fields", ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :base_info,
          %{
            title: "new title",
            slug: "new-slug"
          },
          user,
          Ecto.UUID.generate()
        )

      {:ok, community} = ORM.find(Community, community.id)

      assert community.title == "new title"
      assert community.slug == "new-slug"
    end

    test "base info emits one public presentation invalidation", ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())
      before_count = Repo.aggregate(CMS.Outbox.Event, :count)

      assert {:ok, _dashboard} =
               CMS.Dashboard.update(
                 community,
                 :base_info,
                 %{
                   homepage: "https://groupher.com",
                   title: "One invalidation"
                 },
                 user,
                 Ecto.UUID.generate()
               )

      assert Repo.aggregate(CMS.Outbox.Event, :count) == before_count + 1
    end

    test "update base info should reject invalid slug format", ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())
      {:ok, before_update} = ORM.find(Community, community.id, preload: :dashboard)

      assert {:error, %Ecto.Changeset{}} =
               CMS.Dashboard.update(
                 community,
                 :base_info,
                 %{
                   title: "new title",
                   slug: "new slug"
                 },
                 user,
                 Ecto.UUID.generate()
               )

      {:ok, found} = ORM.find(Community, community.id, preload: :dashboard)

      assert found.title == before_update.title
      assert found.slug == before_update.slug
      assert found.dashboard.base_info.slug == before_update.dashboard.base_info.slug
      assert found.dashboard.base_info.title == before_update.dashboard.base_info.title
    end

    test "update base info logo should keep provided path", ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      asset_path = "ugc/_tmp/2023-10-14/73l5_groupher.png"

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :base_info,
          %{
            logo: asset_path,
            favicon: asset_path
          },
          user,
          Ecto.UUID.generate()
        )

      {:ok, community} = ORM.find(Community, community.id)

      assert community.logo == asset_path
      assert community.favicon == asset_path
    end

    # test "update base info logo should skip persist when not in ugc/_tmp prefix",
    #      ~m(community_attrs user)a do
    #   {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

    #   {:ok, _} =
    #     CMS.Dashboard.update(community, :base_info, %{
    #       logo: "ugc/2023-10-14/73l5_groupher.png",
    #       favicon: "ugc/2023-10-14/73l5_groupher.png"
    #     }, user, Ecto.UUID.generate())

    #   {:ok, community} = ORM.find(Community, community.id, preload: :dashboard)

    #   assert community.logo == "ugc/2023-10-14/73l5_groupher.png"
    #   assert community.dashboard.base_info.favicon == "ugc/2023-10-14/73l5_groupher.png"
    # end

    test "can update seo in community dashboard", ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :seo,
          %{
            og_title: "groupher",
            og_description: "forum sass provider"
          },
          user,
          Ecto.UUID.generate()
        )

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)

      assert find_community.dashboard.seo.og_title == "groupher"
      assert find_community.dashboard.seo.og_description == "forum sass provider"
    end

    test "can update wallpaper in community dashboard", ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :wallpaper,
          %{
            light: %{
              type: "gradient",
              source: "orange",
              pattern: %{
                "enabled" => true,
                "id" => "02",
                "intensity" => 65,
                "tone" => "light"
              },
              effect: %{
                "blurIntensity" => 35,
                "brightness" => 85,
                "saturation" => 120
              },
              gradient: %{
                "version" => 2,
                "renderer" => "flow",
                "preset" => "test",
                "seed" => 1,
                "colors" => ["#fff", "#000"],
                "angle" => 45,
                "softness" => 60,
                "warp" => 50,
                "scale" => 60,
                "contrast" => 100,
                "brightness" => 100
              },
              texture: %{"enabled" => true, "type" => "ascii", "intensity" => 55, "params" => %{}}
            },
            dark: %{
              type: "gradient",
              source: "purple",
              pattern: %{
                "enabled" => true,
                "id" => "03",
                "intensity" => 35,
                "tone" => "dark"
              },
              effect: %{
                "blurIntensity" => 15,
                "brightness" => 90,
                "saturation" => 80
              },
              gradient: %{
                "version" => 2,
                "renderer" => "linear",
                "preset" => "dark-test",
                "colors" => ["#111", "#333"],
                "angle" => 90,
                "spread" => 50
              },
              texture: %{"enabled" => true, "type" => "tile", "intensity" => 45, "params" => %{}}
            }
          },
          user,
          Ecto.UUID.generate()
        )

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)

      assert find_community.dashboard.wallpaper.light.source == "orange"
      assert find_community.dashboard.wallpaper.dark.source == "purple"
      assert find_community.dashboard.wallpaper.light.type == "gradient"
      assert find_community.dashboard.wallpaper.dark.type == "gradient"
      assert find_community.dashboard.wallpaper.light.pattern["id"] == "02"
      assert find_community.dashboard.wallpaper.dark.pattern["id"] == "03"
      assert find_community.dashboard.wallpaper.light.pattern["intensity"] == 65
      assert find_community.dashboard.wallpaper.dark.pattern["intensity"] == 35
      assert find_community.dashboard.wallpaper.light.pattern["tone"] == "light"
      assert find_community.dashboard.wallpaper.dark.pattern["tone"] == "dark"
      assert find_community.dashboard.wallpaper.light.effect["blurIntensity"] == 35
      assert find_community.dashboard.wallpaper.dark.effect["blurIntensity"] == 15
      assert find_community.dashboard.wallpaper.light.effect["brightness"] == 85
      assert find_community.dashboard.wallpaper.dark.effect["brightness"] == 90
      assert find_community.dashboard.wallpaper.light.effect["saturation"] == 120
      assert find_community.dashboard.wallpaper.dark.effect["saturation"] == 80
      assert find_community.dashboard.wallpaper.light.gradient["preset"] == "test"
      assert find_community.dashboard.wallpaper.light.gradient["renderer"] == "flow"
      assert find_community.dashboard.wallpaper.dark.gradient["preset"] == "dark-test"
      assert find_community.dashboard.wallpaper.light.texture["enabled"] == true
      assert find_community.dashboard.wallpaper.dark.texture["enabled"] == true
      assert find_community.dashboard.wallpaper.light.texture["type"] == "ascii"
      assert find_community.dashboard.wallpaper.light.texture["intensity"] == 55
      assert find_community.dashboard.wallpaper.dark.texture["type"] == "tile"
      assert find_community.dashboard.wallpaper.dark.texture["intensity"] == 45
    end

    test "can update wallpaper dots texture", ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :wallpaper,
          %{
            light: %{texture: %{"type" => "dots", "intensity" => 55, "params" => %{}}}
          },
          user,
          Ecto.UUID.generate()
        )

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)

      assert find_community.dashboard.wallpaper.light.texture["type"] == "dots"
      assert find_community.dashboard.wallpaper.light.texture["intensity"] == 55
    end

    test "can update existing wallpaper bg config without embedded ids",
         ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())
      {:ok, dashboard} = ORM.find_by(CommunityDashboard, community_id: community.id)
      wallpaper = dashboard.wallpaper |> Helper.Utils.strip_struct()

      {:ok, _dashboard} =
        dashboard
        |> Ecto.Changeset.change()
        |> Ecto.Changeset.put_change(:wallpaper, wallpaper)
        |> Repo.update()

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :wallpaper,
          %{
            light: %{texture: %{"type" => "dots", "intensity" => 42, "params" => %{}}}
          },
          user,
          Ecto.UUID.generate()
        )

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)

      assert find_community.dashboard.wallpaper.light.texture["type"] == "dots"
      assert find_community.dashboard.wallpaper.light.texture["intensity"] == 42
      assert find_community.dashboard.wallpaper.dark.source == "amber_mauve"
    end

    test "can update wallpaper oil texture", ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :wallpaper,
          %{
            light: %{texture: %{"type" => "oil", "intensity" => 68, "params" => %{}}}
          },
          user,
          Ecto.UUID.generate()
        )

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)

      assert find_community.dashboard.wallpaper.light.texture["type"] == "oil"
      assert find_community.dashboard.wallpaper.light.texture["intensity"] == 68
    end

    test "can update wallpaper tile texture", ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :wallpaper,
          %{
            light: %{texture: %{"type" => "tile", "intensity" => 72, "params" => %{}}}
          },
          user,
          Ecto.UUID.generate()
        )

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)

      assert find_community.dashboard.wallpaper.light.texture["type"] == "tile"
      assert find_community.dashboard.wallpaper.light.texture["intensity"] == 72
    end

    test "can update layout in community dashboard", ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :layout,
          %{
            post_layout: "cover",
            changelog_layout: "simple",
            topbar_enabled: true
          },
          user,
          Ecto.UUID.generate()
        )

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)

      assert find_community.dashboard.layout.post_layout == :cover
      assert find_community.dashboard.layout.changelog_layout == :simple
      assert find_community.dashboard.layout.topbar_enabled == true
    end

    test "rejects unsupported kanban boards in community dashboard", ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      assert {:error, %Ecto.Changeset{} = changeset} =
               CMS.Dashboard.update(
                 community,
                 :layout,
                 %{
                   kanban_boards: [:todo, :invalid_board]
                 },
                 user,
                 Ecto.UUID.generate()
               )

      assert {:kanban_boards, {"is invalid", _}} =
               List.keyfind(changeset.errors, :kanban_boards, 0)
    end

    test "rejects duplicate kanban boards in community dashboard", ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      assert {:error, %Ecto.Changeset{} = changeset} =
               CMS.Dashboard.update(
                 community,
                 :layout,
                 %{
                   kanban_boards: [:todo, :todo, :done]
                 },
                 user,
                 Ecto.UUID.generate()
               )

      assert {:kanban_boards, {"contains duplicate kanban boards", _}} =
               List.keyfind(changeset.errors, :kanban_boards, 0)
    end

    test "rejects nil kanban boards in community dashboard", ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      assert {:error, %Ecto.Changeset{} = changeset} =
               CMS.Dashboard.update(
                 community,
                 :layout,
                 %{
                   kanban_boards: nil
                 },
                 user,
                 Ecto.UUID.generate()
               )

      assert {:kanban_boards, {"can't be blank", _}} =
               List.keyfind(changeset.errors, :kanban_boards, 0)
    end

    test "rejects empty kanban boards in community dashboard", ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      assert {:error, %Ecto.Changeset{} = changeset} =
               CMS.Dashboard.update(
                 community,
                 :layout,
                 %{
                   kanban_boards: []
                 },
                 user,
                 Ecto.UUID.generate()
               )

      assert {:kanban_boards, {"contains unsupported kanban boards", _}} =
               List.keyfind(changeset.errors, :kanban_boards, 0)
    end

    test "rejects unsupported thread emotions in community dashboard",
         ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      assert {:error, %Ecto.Changeset{} = changeset} =
               CMS.Dashboard.update(
                 community,
                 :thread_emotions,
                 %{
                   post: [:beer, :invalid_emotion]
                 },
                 user,
                 Ecto.UUID.generate()
               )

      assert {:post, {"is invalid", _}} = List.keyfind(changeset.errors, :post, 0)
    end

    test "can update rss in community dashboard", ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :rss,
          %{
            rss_feed_type: "full",
            rss_feed_count: 25
          },
          user,
          Ecto.UUID.generate()
        )

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)

      assert find_community.dashboard.rss.rss_feed_type == :full
      assert find_community.dashboard.rss.rss_feed_count == 25
    end

    test "rss updates keep existing values when updating incrementally",
         ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :rss,
          %{
            rss_feed_type: "full"
          },
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :rss,
          %{
            rss_feed_count: 25
          },
          user,
          Ecto.UUID.generate()
        )

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)

      assert find_community.dashboard.rss.rss_feed_type == :full
      assert find_community.dashboard.rss.rss_feed_count == 25
    end

    test "can update alias in community dashboard", ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :name_alias,
          [
            %{
              slug: "slug",
              name: "name",
              original: "original",
              group: "group"
            }
          ],
          user,
          Ecto.UUID.generate()
        )

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)

      first = find_community.dashboard.name_alias |> Enum.at(0)

      assert first.slug == "slug"
      assert first.name == "name"
      assert first.original == "original"
      assert first.group == "group"
    end

    test "should overwrite all alias in community dashboard every time",
         ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :name_alias,
          [
            %{
              slug: "slug",
              name: "name",
              original: "original",
              group: "group"
            },
            %{
              slug: "raw2",
              name: "name2",
              original: "original2",
              group: "group2"
            }
          ],
          user,
          Ecto.UUID.generate()
        )

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)

      assert find_community.dashboard.name_alias |> length == 2

      first = find_community.dashboard.name_alias |> Enum.at(0)
      second = find_community.dashboard.name_alias |> Enum.at(1)

      assert first.slug == "slug"
      assert second.slug == "raw2"

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :name_alias,
          [
            %{
              slug: "raw3",
              name: "name3",
              original: "original3",
              group: "group3"
            }
          ],
          user,
          Ecto.UUID.generate()
        )

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)
      assert find_community.dashboard.name_alias |> length == 1

      third = find_community.dashboard.name_alias |> Enum.at(0)
      assert third.slug == "raw3"
    end

    test "can update header links in community dashboard", ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :header_links,
          [
            %{
              id: "link-1",
              type: :link,
              title: "title",
              url: "link"
            },
            %{
              id: "group-1",
              type: :group,
              title: "group",
              links: [
                %{id: "child-1", title: "child", url: "child-link"}
              ]
            }
          ],
          user,
          Ecto.UUID.generate()
        )

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)

      first = find_community.dashboard.header_links |> Enum.at(0)

      assert first.title == "title"
      assert first.url == "link"

      second = find_community.dashboard.header_links |> Enum.at(1)
      assert second.title == "group"
      assert second.links |> List.first() |> Map.get(:title) == "child"
    end

    test "should overwrite all header links in community dashboard every time",
         ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :header_links,
          [
            %{
              id: "link-1",
              type: :link,
              title: "title",
              url: "link"
            },
            %{
              id: "link-2",
              type: :link,
              title: "title2",
              url: "link2"
            }
          ],
          user,
          Ecto.UUID.generate()
        )

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)

      assert find_community.dashboard.header_links |> length == 2

      first = find_community.dashboard.header_links |> Enum.at(0)
      second = find_community.dashboard.header_links |> Enum.at(1)

      assert first.title == "title"
      assert first.url == "link"
      assert second.title == "title2"
      assert second.url == "link2"

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :header_links,
          [
            %{
              id: "link-3",
              type: :link,
              title: "title3",
              url: "link3"
            }
          ],
          user,
          Ecto.UUID.generate()
        )

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)
      assert find_community.dashboard.header_links |> length == 1

      third = find_community.dashboard.header_links |> Enum.at(0)
      assert third.title == "title3"
    end

    test "can update footer links in community dashboard", ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :footer_links,
          [
            %{
              id: "group-1",
              type: :group,
              title: "title",
              links: [%{id: "link-1", title: "link-title", url: "link"}]
            }
          ],
          user,
          Ecto.UUID.generate()
        )

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)

      first = find_community.dashboard.footer_links |> Enum.at(0)

      assert first.title == "title"
      assert first.links |> List.first() |> Map.get(:url) == "link"
    end

    test "rejects non-list dashboard link payloads", ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      assert {:error, %ErrorCat.Error{reason: :custom, details: "invalid dashboard links"}} =
               CMS.Dashboard.update(
                 community,
                 :header_links,
                 %{id: "not-list"},
                 user,
                 Ecto.UUID.generate()
               )

      assert {:error, %ErrorCat.Error{reason: :custom, details: "invalid dashboard links"}} =
               CMS.Dashboard.update(
                 community,
                 :footer_links,
                 %{id: "not-list"},
                 user,
                 Ecto.UUID.generate()
               )

      assert {:error, %ErrorCat.Error{reason: :custom, details: "invalid dashboard links"}} =
               CMS.Dashboard.update(
                 community,
                 :footer_oneline_links,
                 %{id: "not-list"},
                 user,
                 Ecto.UUID.generate()
               )
    end

    test "should overwrite all footer links in community dashboard every time",
         ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :footer_links,
          [
            %{
              id: "group-1",
              type: :group,
              title: "title",
              links: [%{id: "link-1", title: "link-title", url: "link"}]
            },
            %{
              id: "group-2",
              type: :group,
              title: "title2",
              links: [%{id: "link-2", title: "link-title2", url: "link2"}]
            }
          ],
          user,
          Ecto.UUID.generate()
        )

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)

      assert find_community.dashboard.footer_links |> length == 2

      first = find_community.dashboard.footer_links |> Enum.at(0)
      second = find_community.dashboard.footer_links |> Enum.at(1)

      assert first.title == "title"
      assert second.title == "title2"

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :footer_links,
          [
            %{
              id: "group-3",
              type: :group,
              title: "title3",
              links: []
            }
          ],
          user,
          Ecto.UUID.generate()
        )

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)
      assert find_community.dashboard.footer_links |> length == 1

      third = find_community.dashboard.footer_links |> Enum.at(0)
      assert third.title == "title3"
      assert third.links == []
    end

    test "can update media reports in community dashboard", ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :media_reports,
          [
            %{
              title: "report title",
              favicon: "https://favicon.com",
              site_name: "site name",
              url: "https://whatever.com"
            }
          ],
          user,
          Ecto.UUID.generate()
        )

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)

      first = find_community.dashboard.media_reports |> Enum.at(0)

      assert first.title == "report title"
      assert first.favicon == "https://favicon.com"
      assert first.site_name == "site name"
      assert first.url == "https://whatever.com"
    end

    test "should overwrite all media reports in community dashboard every time",
         ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :media_reports,
          [
            %{
              title: "report title",
              favicon: "https://favicon.com",
              site_name: "site name",
              url: "https://whatever.com"
            }
          ],
          user,
          Ecto.UUID.generate()
        )

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)

      first = find_community.dashboard.media_reports |> Enum.at(0)

      assert first.title == "report title"

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :media_reports,
          [
            %{
              title: "report title 2",
              favicon: "https://favicon.com",
              site_name: "site name",
              url: "https://whatever.com"
            },
            %{
              title: "report title 3",
              favicon: "https://favicon.com",
              site_name: "site name",
              url: "https://whatever.com"
            }
          ],
          user,
          Ecto.UUID.generate()
        )

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)
      assert find_community.dashboard.media_reports |> length == 2

      first = find_community.dashboard.media_reports |> Enum.at(0)

      assert first.title == "report title 2"
    end

    test "can update docs FAQ in community dashboard", ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :doc_faq,
          %{
            title: "FAQ",
            desc: "Common docs questions",
            grouped_view: true,
            group_items: [
              %{
                id: "grp_basics",
                title: "Basics",
                index: 0,
                items: [
                  %{
                    id: "faq_intro",
                    title: "What is docs?",
                    index: 0,
                    detail: "Docs are product help content."
                  }
                ]
              }
            ],
            flat_items: []
          },
          user,
          Ecto.UUID.generate()
        )

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)

      faq = find_community.dashboard.doc_faq
      first_group = faq.group_items |> Enum.at(0)
      first_item = first_group.items |> Enum.at(0)

      assert faq.title == "FAQ"
      assert faq.desc == "Common docs questions"
      assert first_group.title == "Basics"
      assert first_item.detail == "Docs are product help content."
    end

    test "should update docs FAQ as one dashboard section",
         ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :doc_faq,
          %{
            title: "FAQ",
            desc: "Common docs questions",
            grouped_view: true,
            group_items: [
              %{id: "grp_basics", title: "Basics", index: 0, items: []},
              %{id: "grp_usage", title: "Usage", index: 1, items: []}
            ],
            flat_items: []
          },
          user,
          Ecto.UUID.generate()
        )

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)

      assert find_community.dashboard.doc_faq.group_items |> length == 2

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :doc_faq,
          %{
            title: "FAQ",
            desc: "Flat FAQ",
            grouped_view: false,
            group_items: [
              %{
                id: "grp_basics",
                title: "Basics",
                index: 0,
                items: []
              }
            ],
            flat_items: [
              %{id: "faq_general", title: "General question", detail: "Answer", index: 0}
            ]
          },
          user,
          Ecto.UUID.generate()
        )

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)
      assert find_community.dashboard.doc_faq.group_items |> length == 1

      faq = find_community.dashboard.doc_faq
      item = faq.flat_items |> Enum.at(0)
      assert faq.grouped_view == false
      assert item.detail == "Answer"
    end

    test "can update social links in community dashboard", ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :social_links,
          [
            %{
              type: "twitter",
              link: "https://link.com"
            }
          ],
          user,
          Ecto.UUID.generate()
        )

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)

      first = find_community.dashboard.social_links |> Enum.at(0)

      assert first.type == "twitter"
      assert first.link == "https://link.com"
    end

    test "should overwrite all social links in community dashboard every time",
         ~m(community_attrs user)a do
      {:ok, community} = CMS.Communities.create(community_attrs, user, Ecto.UUID.generate())

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :social_links,
          [
            %{
              type: "twitter",
              link: "https://link.com"
            },
            %{
              type: "zhihu",
              link: "https://zhihu.com"
            }
          ],
          user,
          Ecto.UUID.generate()
        )

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)

      assert find_community.dashboard.social_links |> length == 2

      first = find_community.dashboard.social_links |> Enum.at(0)
      second = find_community.dashboard.social_links |> Enum.at(1)

      assert first.type == "twitter"
      assert second.type == "zhihu"

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :social_links,
          [
            %{
              type: "wechat",
              link: "https://wechat.com"
            }
          ],
          user,
          Ecto.UUID.generate()
        )

      {:ok, find_community} = ORM.find(Community, community.id, preload: :dashboard)
      assert find_community.dashboard.social_links |> length == 1

      third = find_community.dashboard.social_links |> Enum.at(0)
      assert third.type == "wechat"
      assert third.link == "https://wechat.com"
    end
  end
end
