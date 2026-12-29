defmodule GroupherServerWeb.Schema.CMS.Mutations.Dashboard do
  @moduledoc """
  GraphQL mutations for community dashboard configuration.

  Provides dashboard section updates such as base info, SEO, layout, links,
  theme presets, RSS options, media reports, and FAQ content.

  Business position:

      Client
        -> Absinthe schema / Dashboard
        -> resolver or domain context
        -> GraphQL response
  """

  use Helper.GqlSchemaSuite

  import GroupherServerWeb.Schema.Helper.Fields, only: [dsb_args: 1, dsb_args: 2]
  alias GroupherServer.Passport
  alias Passport.GateAction, as: Action

  object :cms_dsb_mutations do
    @desc "Exports Activity evidence and records the export before returning the artifact"
    field :export_community_activity, non_null(:community_activity_export) do
      arg(:community, non_null(:string))
      arg(:selection, non_null(:community_activity_selection_input))
      arg(:format, non_null(:community_activity_export_format))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.audit_read())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Activity.export_community_activity/3)
    end

    @desc "update base info in dashboard"
    field :update_dashboard_base_info, :dsb do
      arg(:community, non_null(:string))
      arg(:dsb_section, :dsb_section, default_value: :base_info)

      dsb_args(:base_info)

      middleware(M.Authorize, :login)
      # middleware(M.PublishThrottle)
      # middleware(M.PublishThrottle, interval: 3, hour_limit: 15, day_limit: 30)
      middleware(M.FrontDesk, :community)

      resolve(&R.CMS.Dashboard.update_dashboard/3)
    end

    @desc "update seo in dashboard"
    field :update_dashboard_seo, :dsb do
      arg(:community, non_null(:string))
      arg(:dsb_section, :dsb_section, default_value: :seo)

      dsb_args(:seo)

      middleware(M.Authorize, :login)
      # middleware(M.PublishThrottle)
      # middleware(M.PublishThrottle, interval: 3, hour_limit: 15, day_limit: 30)
      middleware(M.FrontDesk, :community)

      resolve(&R.CMS.Dashboard.update_dashboard/3)
    end

    @desc "Publishes one current-theme Wallpaper Snapshot"
    field :publish_wallpaper, non_null(:wallpaper_publish_result) do
      arg(:community, non_null(:string))
      arg(:input, non_null(:wallpaper_publish_input))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.community_update())
      middleware(M.FrontDesk, :community)

      resolve(&R.CMS.Wallpaper.publish_wallpaper/3)
    end

    @desc "Updates the Dashboard-owned content surface shadow"
    field :update_dashboard_content_shadow, :dsb do
      arg(:community, non_null(:string))
      arg(:enabled, non_null(:boolean))
      arg(:command_id, non_null(:id))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.community_update())
      middleware(M.FrontDesk, :community)

      resolve(&R.CMS.Dashboard.update_dashboard_content_shadow/3)
    end

    @desc "Updates the community-wide list interaction preference"
    field :update_dashboard_pagi_mode, :dsb do
      arg(:community, non_null(:string))
      arg(:dsb_section, :dsb_section, default_value: :pagi_mode)
      arg(:expected_revision, non_null(:integer))
      arg(:mode, non_null(:pagi_mode))
      arg(:mobile_mode, non_null(:pagi_mode))
      arg(:command_id, non_null(:id))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.community_update())
      middleware(M.FrontDesk, :community)

      resolve(&R.CMS.Dashboard.update_dashboard/3)
    end

    @desc "Prepares the generated images for one current-theme Wallpaper save"
    field :prepare_wallpaper_upload, non_null(:wallpaper_upload_preparation) do
      arg(:community, non_null(:string))
      arg(:input, non_null(:wallpaper_upload_prepare_input))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.community_update())
      middleware(M.FrontDesk, :community)

      resolve(&R.CMS.Wallpaper.prepare_wallpaper_upload/3)
    end

    @desc "Restores one retained Wallpaper Snapshot"
    field :restore_wallpaper_snapshot, non_null(:wallpaper_publish_result) do
      arg(:community, non_null(:string))
      arg(:input, non_null(:wallpaper_restore_snapshot_input))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.community_update())
      middleware(M.FrontDesk, :community)

      resolve(&R.CMS.Wallpaper.restore_wallpaper_snapshot/3)
    end

    @desc "update enable in dashboard"
    field :update_dashboard_enable, :dsb do
      arg(:community, non_null(:string))
      arg(:dsb_section, :dsb_section, default_value: :enable)

      dsb_args(:enable)

      middleware(M.Authorize, :login)
      # middleware(M.PublishThrottle)
      middleware(M.PublishThrottle, interval: 3, hour_limit: 100, day_limit: 100)
      middleware(M.FrontDesk, :community)

      resolve(&R.CMS.Dashboard.update_dashboard/3)
    end

    @desc "update thread-specific emotion settings in dashboard"
    field :update_dashboard_thread_emotions, :dsb do
      arg(:community, non_null(:string))
      arg(:dsb_section, :dsb_section, default_value: :thread_emotions)
      arg(:command_id, non_null(:id))

      arg(:post, list_of(:emotion_type))
      arg(:blog, list_of(:emotion_type))
      arg(:changelog, list_of(:emotion_type))
      arg(:doc, list_of(:emotion_type))
      arg(:post_comment, list_of(:emotion_type))
      arg(:blog_comment, list_of(:emotion_type))
      arg(:changelog_comment, list_of(:emotion_type))
      arg(:doc_comment, list_of(:emotion_type))

      middleware(M.Authorize, :login)
      middleware(M.PublishThrottle, interval: 3, hour_limit: 100, day_limit: 100)
      middleware(M.FrontDesk, :community)

      resolve(&R.CMS.Dashboard.update_dashboard/3)
    end

    @desc "update layout in dashboard"
    field :update_dashboard_layout, :dsb do
      arg(:community, non_null(:string))
      arg(:dsb_section, :dsb_section, default_value: :layout)

      dsb_args(:layout,
        except: [
          :theme_preset,
          :custom_theme_preset
        ]
      )

      middleware(M.Authorize, :login)
      # middleware(M.PublishThrottle)
      # middleware(M.PublishThrottle, interval: 3, hour_limit: 15, day_limit: 30)
      middleware(M.FrontDesk, :community)

      resolve(&R.CMS.Dashboard.update_dashboard/3)
    end

    @desc "save custom theme preset in dashboard"
    field :save_custom_theme_preset, :dsb do
      arg(:community, non_null(:string))
      arg(:command_id, non_null(:id))
      arg(:theme_preset, non_null(:dsb_theme_preset))
      arg(:theme_preset_base, non_null(:dsb_theme_preset))
      arg(:theme_overwrite, :json)

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.dashboard_theme_update())
      # middleware(M.PublishThrottle)
      # middleware(M.PublishThrottle, interval: 3, hour_limit: 15, day_limit: 30)
      middleware(M.FrontDesk, :community)

      resolve(&R.CMS.Dashboard.save_custom_theme_preset/3)
    end

    @desc "select read-only theme preset in dashboard"
    field :select_theme_preset, :dsb do
      arg(:community, non_null(:string))
      arg(:command_id, non_null(:id))
      arg(:theme_preset, non_null(:dsb_theme_preset))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.dashboard_theme_update())
      # middleware(M.PublishThrottle)
      # middleware(M.PublishThrottle, interval: 3, hour_limit: 15, day_limit: 30)
      middleware(M.FrontDesk, :community)

      resolve(&R.CMS.Dashboard.select_theme_preset/3)
    end

    @desc "update rss in dashboard"
    field :update_dashboard_rss, :dsb do
      arg(:community, non_null(:string))
      arg(:dsb_section, :dsb_section, default_value: :rss)

      dsb_args(:rss)

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.dashboard_rss_update())

      # middleware(M.PublishThrottle)
      middleware(M.PublishThrottle, interval: 3, hour_limit: 15, day_limit: 30)
      middleware(M.FrontDesk, :community)

      resolve(&R.CMS.Dashboard.update_dashboard/3)
    end

    @desc "update name alias in dashboard"
    field :update_dashboard_name_alias, :dsb do
      arg(:community, non_null(:string))
      arg(:dsb_section, :dsb_section, default_value: :name_alias)
      arg(:command_id, non_null(:id))

      arg(:name_alias, list_of(:dsb_alias_map))

      middleware(M.Authorize, :login)
      # middleware(M.PublishThrottle)
      # middleware(M.PublishThrottle, interval: 3, hour_limit: 15, day_limit: 30)
      middleware(M.FrontDesk, :community)

      resolve(&R.CMS.Dashboard.update_dashboard/3)
    end

    @desc "update header links in dashboard"
    field :update_dashboard_header_links, :dsb do
      arg(:community, non_null(:string))
      arg(:dsb_section, :dsb_section, default_value: :header_links)
      arg(:command_id, non_null(:id))

      arg(:header_links, list_of(:dsb_link_map))

      middleware(M.Authorize, :login)
      # middleware(M.PublishThrottle)
      # middleware(M.PublishThrottle, interval: 3, hour_limit: 15, day_limit: 30)
      middleware(M.FrontDesk, :community)

      resolve(&R.CMS.Dashboard.update_dashboard/3)
    end

    @desc "update footer links in dashboard"
    field :update_dashboard_footer_links, :dsb do
      arg(:community, non_null(:string))
      arg(:dsb_section, :dsb_section, default_value: :footer_links)
      arg(:command_id, non_null(:id))
      arg(:footer_links, list_of(:dsb_link_map))

      middleware(M.Authorize, :login)
      # middleware(M.PublishThrottle)
      # middleware(M.PublishThrottle, interval: 3, hour_limit: 15, day_limit: 30)
      middleware(M.FrontDesk, :community)

      resolve(&R.CMS.Dashboard.update_dashboard/3)
    end

    @desc "update footer oneline links in dashboard"
    field :update_dashboard_footer_oneline_links, :dsb do
      arg(:community, non_null(:string))
      arg(:dsb_section, :dsb_section, default_value: :footer_oneline_links)
      arg(:command_id, non_null(:id))
      arg(:footer_oneline_links, list_of(:dsb_link_child_map))

      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)

      resolve(&R.CMS.Dashboard.update_dashboard/3)
    end

    @desc "update social links in dashboard"
    field :update_dashboard_social_links, :dsb do
      arg(:community, non_null(:string))
      arg(:dsb_section, :dsb_section, default_value: :social_links)
      arg(:command_id, non_null(:id))

      arg(:social_links, list_of(:dsb_social_link_map))

      middleware(M.Authorize, :login)
      # middleware(M.PublishThrottle)
      # middleware(M.PublishThrottle, interval: 3, hour_limit: 15, day_limit: 30)
      middleware(M.FrontDesk, :community)

      resolve(&R.CMS.Dashboard.update_dashboard/3)
    end

    @desc "update media reports in dashboard"
    field :update_dashboard_media_reports, :dsb do
      arg(:community, non_null(:string))
      arg(:dsb_section, :dsb_section, default_value: :media_reports)
      arg(:command_id, non_null(:id))
      arg(:media_reports, list_of(:dsb_media_report_map))

      middleware(M.Authorize, :login)
      # middleware(M.PublishThrottle)
      # middleware(M.PublishThrottle, interval: 3, hour_limit: 15, day_limit: 30)
      middleware(M.FrontDesk, :community)

      resolve(&R.CMS.Dashboard.update_dashboard/3)
    end

    @desc "update third-party analytics integrations in dashboard"
    field :update_dashboard_third_party_analytics, :dsb do
      arg(:community, non_null(:string))
      arg(:dsb_section, :dsb_section, default_value: :third_party_analytics)
      arg(:command_id, non_null(:id))
      arg(:third_party_analytics, list_of(:dsb_third_party_analytics_input))

      middleware(M.Authorize, :login)
      middleware(M.PublishThrottle, interval: 3, hour_limit: 15, day_limit: 30)
      middleware(M.FrontDesk, :community)

      resolve(&R.CMS.Dashboard.update_dashboard/3)
    end

    @desc "update docs FAQ in dashboard"
    field :update_dashboard_doc_faq, :dsb do
      arg(:community, non_null(:string))
      arg(:dsb_section, :dsb_section, default_value: :doc_faq)
      arg(:command_id, non_null(:id))

      arg(:doc_faq, non_null(:dsb_doc_faq_input))

      middleware(M.Authorize, :login)
      # middleware(M.PublishThrottle)
      # middleware(M.PublishThrottle, interval: 3, hour_limit: 15, day_limit: 30)
      middleware(M.FrontDesk, :community)

      resolve(&R.CMS.Dashboard.update_dashboard/3)
    end
  end
end
