Code.require_file("seed_helper.exs", __DIR__)

defmodule GroupherServer.Seed.ContextTest do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.CMS

  test "seed and GraphQL share the verb-first Context entrypoints" do
    Code.ensure_loaded!(CMS)
    refute function_exported?(CMS, :create_community, 2)

    for {current, previous, arities} <- [
          {:create_community, :communities_create, [3]},
          {:request_community_destruction, :communities_request_destroy, [1, 2, 3]},
          {:create_community_admin_request, :communities_admins_create, [6]},
          {:decide_community_admin_request, :communities_admins_decide, [6]},
          {:cancel_community_admin_request, :communities_admins_cancel, [4]},
          {:update_community_admin_permissions, :communities_admins_update_permissions, [6]},
          {:remove_community_admin, :communities_admins_remove, [5]},
          {:cancel_article_co_author_request, :articles_co_authors_cancel_request, [4]},
          {:leave_article_co_author_role, :articles_co_authors_leave_member, [4]},
          {:search_community_admin_candidates, :communities_admins_candidates, [3]},
          {:page_community_admins, :communities_admins_page, [3]},
          {:page_community_admin_memberships, :communities_admins_members, [4]},
          {:page_community_admin_requests, :communities_admins_requests, [3]},
          {:leave_community_admin_role, :communities_admins_leave, [4]},
          {:get_current_community_admin_membership, :communities_admins_current, [2]},
          {:check_community_admin_management_access, :communities_admins_management_allowed, [2]},
          {:search_article_co_author_candidates, :articles_co_authors_candidates, [3]},
          {:page_article_co_authors, :articles_co_authors_members, [3]},
          {:page_article_co_author_requests, :articles_co_authors_requests, [3]},
          {:get_current_article_co_author_permissions, :articles_co_authors_permissions, [2]},
          {:create_article_co_author_request, :articles_co_authors_create_request, [6]},
          {:decide_article_co_author_request, :articles_co_authors_decide_request, [6]},
          {:update_article_co_author_permissions, :articles_co_authors_update_permissions, [6]},
          {:remove_article_co_author, :articles_co_authors_remove_member, [5]},
          {:reject_co_author_working_copy_access, :articles_co_authors_reject_working_copy_access,
           [2]}
        ],
        arity <- arities do
      assert function_exported?(CMS, current, arity)
      refute function_exported?(CMS, previous, arity)
    end
  end

  test "community, category and tag facade names use the shared vocabulary" do
    exports = CMS.__info__(:functions)

    for {current, previous} <- [
          {:update_community, :communities_update},
          {:fetch_community, :communities_fetch},
          {:page_communities, :communities_paged},
          {:list_community_categories, :communities_categories},
          {:check_community_slug_availability, :communities_check_name},
          {:create_community_category, :communities_create_category},
          {:update_community_category, :communities_update_category},
          {:delete_community_category, :communities_delete_category},
          {:assign_community_category, :communities_set_category},
          {:unassign_community_category, :communities_unset_category},
          {:create_community_tag, :communities_create_tag},
          {:update_community_tag, :communities_update_tag},
          {:delete_community_tag, :communities_delete_tag},
          {:tag_article, :communities_set_tag},
          {:untag_article, :communities_unset_tag},
          {:create_community_tag_group, :communities_create_tag_group},
          {:update_community_tag_group, :communities_update_tag_group},
          {:delete_community_tag_group, :communities_delete_tag_group},
          {:list_community_tag_groups, :communities_tag_groups},
          {:get_community_tag_stats, :communities_tag_stats},
          {:reindex_community_tag_groups, :communities_reindex_tag_groups},
          {:reindex_tags_in_group, :communities_reindex_tags_in_group},
          {:reindex_tags_across_groups, :communities_reindex_tags_across_groups},
          {:subscribe_to_community, :communities_subscribe},
          {:unsubscribe_from_community, :communities_unsubscribe}
        ] do
      assert Enum.any?(exports, fn {name, _arity} -> name == current end)
      refute Enum.any?(exports, fn {name, _arity} -> name == previous end)
    end
  end

  test "article, theme and asset facade names use the shared vocabulary" do
    exports = CMS.__info__(:functions)

    for {current, previous} <- [
          {:create_article, :articles_create_article},
          {:create_and_publish_article, :articles_create_and_publish_article},
          {:publish_article, :articles_publish_article},
          {:save_article_working_copy, :articles_save_working_copy},
          {:delete_article_working_copy, :articles_delete_working_copy},
          {:fork_article_snapshot, :articles_fork_snapshot},
          {:save_custom_theme_preset, :dashboard_save_custom_theme_preset},
          {:select_theme_preset, :dashboard_select_theme_preset},
          {:page_community_assets, :assets_page},
          {:page_asset_references, :assets_refs},
          {:register_community_asset, :assets_register_to_community},
          {:create_community_asset_upload_intent, :assets_create_upload_intent},
          {:complete_asset_upload, :assets_complete_upload},
          {:delete_community_asset, :assets_delete},
          {:prepare_wallpaper_upload, :wallpaper_prepare_upload},
          {:publish_wallpaper, :wallpaper_publish},
          {:restore_wallpaper_snapshot, :wallpaper_restore_snapshot}
        ] do
      assert Enum.any?(exports, fn {name, _arity} -> name == current end)
      refute Enum.any?(exports, fn {name, _arity} -> name == previous end)
    end
  end
end
