defmodule GroupherServerWeb.Schema.CMS.Queries do
  @moduledoc """
  Public CMS query fields exposed in the GraphQL schema.

  This module defines read-only CMS entry points consumed by clients in
  GraphQL Playground, including communities, categories, comments, reports,
  and dashboard-related query surfaces.

  Business position:

      Client
        -> Absinthe schema / Queries
        -> resolver or domain context
        -> GraphQL response
  """

  use Helper.GqlSchemaSuite
  import GroupherServerWeb.Schema.Helper.Queries

  alias GroupherServer.{CMS, Passport}
  alias Passport.GateAction, as: Action

  object :cms_queries do
    @desc "社区诊断日志"
    field :paged_community_logs, :community_logs do
      arg(:community, non_null(:string))
      arg(:filter, :community_log_filter)
      arg(:cursor, :string)
      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.logger_read())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Logs.list/3)
    end

    @desc "社区诊断日志"
    field :community_log_stats, :community_log_stats do
      arg(:community, non_null(:string))
      arg(:filter, :community_log_filter)
      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.logger_read())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Logs.stats/3)
    end

    @desc "社区诊断日志"
    field :community_log, :community_log do
      arg(:community, non_null(:string))
      arg(:filter, :community_log_filter)
      arg(:event_id, non_null(:id))
      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.logger_read())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Logs.detail/3)
    end

    @desc "当前社区的诊断发现"
    field :paged_community_findings, :community_findings do
      arg(:community, non_null(:string))
      arg(:filter, :community_finding_filter)
      arg(:cursor, :string)
      arg(:first, :integer)
      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.logger_read())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Logs.findings/3)
    end

    @desc "当前社区的诊断发现详情"
    field :community_finding, :community_finding do
      arg(:community, non_null(:string))
      arg(:finding_id, non_null(:id))
      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.logger_read())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Logs.finding/3)
    end

    @desc "当前社区发现的诊断证据"
    field :community_finding_evidence, :community_finding_evidence do
      arg(:community, non_null(:string))
      arg(:finding_id, non_null(:id))
      arg(:filter, :community_finding_evidence_filter)
      arg(:snapshot_token, non_null(:string))
      arg(:cursor, :string)
      arg(:first, :integer)
      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.logger_read())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Logs.evidence/3)
    end

    @desc "Admin candidates excluding current members and pending requests"
    field :admin_candidates, non_null(list_of(non_null(:common_user))) do
      arg(:community_ref, non_null(:string))
      arg(:name, non_null(:string))

      middleware(M.Authorize, :login)
      resolve(&R.CMS.CommunityAdmins.candidates/3)
    end

    @desc "Paged Community Admin memberships"
    field :paged_community_admins, non_null(:community_admin_page) do
      arg(:community_ref, non_null(:string))
      pagi()

      middleware(M.Authorize, :login)
      resolve(&R.CMS.CommunityAdmins.admins/3)
    end

    @desc "Paged public Admin identities for a readable Community"
    field :paged_community_admin_members, non_null(:community_admin_directory_page) do
      arg(:community_ref, non_null(:string))
      arg(:filter, :user_list_filter)
      pagi()

      resolve(&R.CMS.CommunityAdmins.members/3)
    end

    @desc "Paged Admin requests visible to the current user"
    field :paged_community_admin_requests, non_null(:community_admin_request_page) do
      arg(:community_ref, non_null(:string))
      pagi()

      middleware(M.Authorize, :login)
      resolve(&R.CMS.CommunityAdmins.requests/3)
    end

    @desc "Current viewer's Admin membership in a Community"
    field :current_community_admin, :community_admin do
      arg(:community_ref, non_null(:string))

      middleware(M.Authorize, :login)
      resolve(&R.CMS.CommunityAdmins.current/3)
    end

    @desc "Whether the viewer can manage Community Admin memberships"
    field :community_admin_management_allowed, non_null(:boolean) do
      arg(:community_ref, non_null(:string))

      middleware(M.Authorize, :login)
      resolve(&R.CMS.CommunityAdmins.management_allowed/3)
    end

    @desc "Paged current co-authors for one Article; requires article.author.manage"
    field :paged_article_co_authors, non_null(:article_co_author_page) do
      arg(:article_id, non_null(:id))
      pagi()

      middleware(M.Authorize, :login)
      resolve(&R.CMS.ArticleCoAuthors.members/3)
    end

    @desc "Search bounded Article co-author invite candidates; requires article.author.manage"
    field :article_co_author_candidates, non_null(list_of(non_null(:common_user))) do
      arg(:article_id, non_null(:id))
      arg(:name, non_null(:string))

      middleware(M.Authorize, :login)
      resolve(&R.CMS.ArticleCoAuthors.candidates/3)
    end

    @desc "Paged Article co-author requests visible to the manager or current subject"
    field :paged_article_co_author_requests, non_null(:article_co_author_request_page) do
      arg(:article_id, non_null(:id))
      pagi()

      middleware(M.Authorize, :login)
      resolve(&R.CMS.ArticleCoAuthors.requests/3)
    end

    @desc "The current viewer's effective permissions for one Article"
    field :article_permissions, non_null(:article_permissions) do
      arg(:article_id, non_null(:id))

      middleware(M.Authorize, :login)
      resolve(&R.CMS.ArticleCoAuthors.permissions/3)
    end

    @desc "Paged ordinary Article Trash for one Community Binding"
    field :community_article_trash_items, non_null(:community_article_trash_page) do
      arg(:community_ref, non_null(:string))
      arg(:thread, non_null(:community_article_trash_thread))
      pagi()

      middleware(M.Authorize, :login)
      resolve(&R.CMS.CommunityTrash.page/3)
    end

    @desc "One ordinary Article Trash record for a Community Binding"
    field :community_article_trash, :community_article_trash_item do
      arg(:community_ref, non_null(:string))
      arg(:thread, non_null(:community_article_trash_thread))
      arg(:id, non_null(:id))

      middleware(M.Authorize, :login)
      resolve(&R.CMS.CommunityTrash.get/3)
    end

    @desc "Read the approval policy for the community Docs queue."
    field :docs_queue_policy, :json do
      arg(:community, non_null(:string))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Docs.docs_queue_policy/3)
    end

    @desc "Preview the changes in the current Docs release queue."
    field :docs_queue_preview, :json do
      arg(:community, non_null(:string))
      arg(:article_id, :id)
      arg(:versions, :json)
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Docs.docs_queue_preview/3)
    end

    @desc "Compare Docs changes against the selected publication or approval baseline."
    field :docs_approval_diff, :json do
      arg(:community, non_null(:string))
      arg(:article_id, :id)
      arg(:versions, :json)
      arg(:baseline, :docs_diff_baseline)
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Docs.docs_approval_diff/3)
    end

    @desc "List previous Docs releases for the community."
    field :docs_release_history, :json do
      arg(:community, non_null(:string))
      arg(:before_id, :integer)
      arg(:limit, :integer)
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Docs.docs_release_history/3)
    end

    @desc "Read one Docs release by its release ID."
    field :docs_release_detail, :json do
      arg(:community, non_null(:string))
      arg(:release_id, non_null(:integer))
      arg(:article_id, :id)
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Docs.docs_release_detail/3)
    end

    @desc "List saved snapshots for the specified Doc."
    field :docs_snapshot_history, :json do
      arg(:community, non_null(:string))
      arg(:article_id, non_null(:id))
      arg(:snapshot_id, :id)
      arg(:cursor, :json)
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Docs.docs_snapshot_history/3)
    end

    @desc "List publication notices for the community."
    field :docs_publication_notices, :json do
      arg(:community, non_null(:string))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Docs.docs_publication_notices/3)
    end

    @desc "Read the current post-publication conflict for an editable Doc"
    field :docs_post_publish_conflict, :docs_post_publish_conflict do
      arg(:community, non_null(:string))
      arg(:article_id, non_null(:id))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Docs.docs_post_publish_conflict/3)
    end

    @desc "Editable WorkingCopies for one Article"
    field :article_working_copies, non_null(list_of(non_null(:article_working_copy))) do
      arg(:article_id, non_null(:id))
      arg(:community, non_null(:string))

      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Articles.article_working_copies/3)
    end

    @desc "Immutable Snapshots for one Article"
    field :article_snapshots, non_null(list_of(non_null(:article_snapshot))) do
      arg(:article_id, non_null(:id))
      arg(:community, non_null(:string))

      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Articles.article_snapshots/3)
    end

    @desc "One immutable Snapshot for an Article editor"
    field :article_snapshot, :article_snapshot do
      arg(:article_id, non_null(:id))
      arg(:snapshot_id, non_null(:id))
      arg(:community, non_null(:string))

      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Articles.article_snapshot/3)
    end

    @desc "Paged immutable editing and publication events for one Article"
    field :paged_article_events, non_null(:json) do
      arg(:article_id, non_null(:id))
      arg(:pagi, :json)
      arg(:type, :article_event_type)
      arg(:actor_id, :id)
      middleware(M.Authorize, :login)
      resolve(&R.CMS.Articles.paged_article_events/3)
    end

    @desc "One immutable Article event and its before/after Diff"
    field :article_event, :json do
      arg(:article_id, non_null(:id))
      arg(:event_id, non_null(:id))
      arg(:pagi, :json)
      middleware(M.Authorize, :login)
      resolve(&R.CMS.Articles.article_event/3)
    end

    @desc "Compares explicit saved Article versions"
    field :article_diff, :json do
      arg(:article_id, non_null(:id))
      arg(:before, non_null(:article_version_ref_input))
      arg(:after, non_null(:article_version_ref_input))
      middleware(M.Authorize, :login)
      resolve(&R.CMS.Articles.article_diff/3)
    end

    @desc "Safe product ArticleLog for one readable Article"
    field :article_logs, non_null(:article_log_page) do
      arg(:article, non_null(:article_path_input))
      pagi()

      middleware(M.FrontDesk, :article)
      resolve(&R.CMS.Activity.article_logs/3)
    end

    @desc "Hourly business metrics for one readable Article"
    field :article_insights, non_null(:article_insights_trend) do
      arg(:article, non_null(:article_path_input))
      arg(:from, :datetime)
      arg(:to, :datetime)
      arg(:metrics, list_of(non_null(:article_insights_metric)))
      arg(:interval, :article_insights_interval, default_value: :hour)
      arg(:emotion, :article_emotion)
      arg(:actor_types, list_of(non_null(:article_insights_actor_type)))
      arg(:is_authenticated, :boolean)

      middleware(M.Authorize, :login)
      resolve(&R.CMS.Analysis.article_insights/3)
    end

    @desc "Distinct accounts interacting in a period, by method and emotion."
    field :article_participation, non_null(:article_participation_counts) do
      arg(:interval, :article_insights_interval)
      arg(:article, non_null(:article_path_input))
      arg(:scope, non_null(:article_participation_scope))
      arg(:from, non_null(:datetime))
      arg(:to, non_null(:datetime))
      middleware(M.Authorize, :login)
      resolve(&R.CMS.Analysis.article_participation/3)
    end

    @desc "Currently disclosable accounts for historical interactions at this article path."
    field :article_interaction_members, non_null(:article_interaction_member_page) do
      arg(:article, non_null(:article_path_input))
      arg(:scope, non_null(:article_participation_scope))
      arg(:from, non_null(:datetime))
      arg(:to, non_null(:datetime))
      arg(:method, :article_interaction_kind)
      arg(:emotion, :article_emotion)
      pagi()
      middleware(M.Authorize, :login)
      resolve(&R.CMS.Analysis.article_interaction_members/3)
    end

    @desc "Current public Article headline stats for one Community/thread batch"
    field :article_stats, non_null(list_of(non_null(:article_stats))) do
      meta(:public_contract, true)
      meta(:public_access, scope: :public, action: "mcp.content.read", locator: [:community])

      meta(:public_limits,
        thread: [only: [:post, :blog, :changelog, :doc]],
        inner_ids: [min: 1, max: 20, item: [local_id: true]]
      )

      arg(:community, non_null(:string))
      arg(:thread, non_null(:thread))
      arg(:inner_ids, non_null(list_of(non_null(:id))))

      resolve(&R.CMS.ArticleStats.article_stats/3)
    end

    @desc "Safe Community Activity timeline across readable resource streams"
    field :community_activity, non_null(:community_activity_page) do
      arg(:community, non_null(:string))
      arg(:selection, non_null(:community_activity_selection_input))
      pagi()

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.audit_read())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Activity.community_activity/3)
    end

    @desc "UTC daily Community Activity counts for the timeline overview"
    field :community_activity_stats, non_null(:community_activity_stats) do
      arg(:community, non_null(:string))
      arg(:selection, non_null(:community_activity_selection_input))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.audit_read())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Activity.community_activity_stats/3)
    end

    @desc "Active Community Activity actions available to the current manager"
    field :community_activity_config, non_null(:community_activity_config) do
      arg(:community, non_null(:string))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.audit_read())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Activity.community_activity_config/3)
    end

    @desc "Reads one safe Community Activity event by event reference"
    field :community_activity_event, :community_activity_event do
      arg(:community, non_null(:string))
      arg(:event_ref, non_null(:id))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.audit_read())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Activity.community_activity_event/3)
    end

    @desc "Current user's Apply admission state and blocking application"
    field :community_application_state, non_null(:community_application_state) do
      middleware(M.Authorize, :login)
      resolve(&R.CMS.CommunityApplications.community_application_state/3)
    end

    @desc "One Community Application owned by the current user"
    field :community_application, :community_application do
      arg(:ref, non_null(:id))
      middleware(M.Authorize, :login)
      resolve(&R.CMS.CommunityApplications.community_application/3)
    end

    @desc "Reviewer-scoped detail for any Community Application"
    field :review_community_application, :community_application do
      arg(:ref, non_null(:id))
      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.community_application_review())
      resolve(&R.CMS.CommunityApplications.review_community_application/3)
    end

    @desc "Reviewer-scoped Community Application queue"
    field :paged_community_applications, non_null(:community_application_page) do
      arg(:filter, non_null(:community_applications_filter))
      pagi()
      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.community_application_review())
      resolve(&R.CMS.CommunityApplications.paged_community_applications/3)
    end

    @desc "Server-trusted origin metadata for an Application Logo"
    field :community_application_logo_origin_info, :application_logo_origin_info do
      arg(:public_ref, non_null(:id))
      middleware(M.ServiceScope, audience: "phoenix:assets-api", scope: "assets:origin:read")
      resolve(&R.CMS.CommunityApplications.community_application_logo_origin_info/3)
    end

    @desc "Current Article Trash memberships"
    field :trashed_articles, :trash_page do
      arg(:community, non_null(:string))
      arg(:thread, non_null(:thread))
      pagi()
      arg(:filter, :trash_filter)

      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Articles.trashed_articles/3)
    end

    @desc "One current Article Trash membership"
    field :trashed_article, :trashed_article do
      arg(:id, non_null(:id))
      arg(:community, non_null(:string))
      arg(:thread, non_null(:thread))

      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Articles.trashed_article/3)
    end

    @desc "Built-in community Web Analysis summary"
    field :analysis_web_summary, :analysis_web_summary do
      meta(:public_contract, true)
      meta(:public_limits, days: [min: 1, max: 90])
      arg(:community, non_null(:string))
      arg(:days, :integer, default_value: 7)

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.analysis_web_read())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Analysis.analysis_web_summary/3)
    end

    @desc "Public Umami website id for built-in community Analysis tracking"
    field :analysis_tracking_website_id, :string do
      arg(:community, non_null(:string))

      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Analysis.analysis_tracking_website_id/3)
    end

    @desc "Public visitor distribution for an enabled community About page"
    field :analysis_visitor_location_map, :analysis_visitor_location_map do
      arg(:community, non_null(:string))

      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Analysis.analysis_visitor_location_map/3)
    end

    @desc "Built-in community Analysis Trends summary and chart"
    field :analysis_trends_overview, :analysis_trends_overview do
      meta(:observation, summary: [:days], feedback: true)
      meta(:public_contract, true)
      meta(:public_profile, :reporting)
      meta(:public_limits, days: [min: 1, max: 90])
      arg(:community, non_null(:string))
      arg(:days, :integer, default_value: 7)

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.analysis_web_read())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Analysis.analysis_trends_overview/3)
    end

    @desc "Current active visitors for the built-in community Analysis"
    field :analysis_active_visitors, :analysis_web_active do
      meta(:public_contract, true)
      arg(:community, non_null(:string))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.analysis_web_read())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Analysis.analysis_active_visitors/3)
    end

    @desc "One built-in community Analysis page dimension"
    field :analysis_trend_pages, :analysis_trend_pages_section do
      meta(:observation, summary: [:days, :dimension], feedback: true)
      meta(:public_contract, true)
      meta(:public_limits, days: [min: 1, max: 90])
      arg(:community, non_null(:string))
      arg(:days, :integer, default_value: 7)
      arg(:dimension, non_null(:analysis_trend_pages_dimension))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.analysis_web_read())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Analysis.analysis_trend_pages/3)
    end

    @desc "Effective grants for the isolated MCP discovery experiment"
    field :mcp_community_capabilities, list_of(non_null(:string)) do
      meta(:public_contract, true)
      meta(:public_profile, :experiment)
      arg(:community, non_null(:string))
      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.analysis_web_read())
      resolve(&R.CMS.Analysis.mcp_community_capabilities/3)
    end

    @desc "One built-in community Analysis source dimension"
    field :analysis_trend_sources, :analysis_trend_sources_section do
      meta(:observation, summary: [:days, :dimension], feedback: false)
      meta(:public_contract, true)
      meta(:public_limits, days: [min: 1, max: 90])
      arg(:community, non_null(:string))
      arg(:days, :integer, default_value: 7)
      arg(:dimension, non_null(:analysis_trend_sources_dimension))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.analysis_web_read())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Analysis.analysis_trend_sources/3)
    end

    @desc "One built-in community Analysis environment dimension"
    field :analysis_trend_environment, :analysis_trend_environment_section do
      meta(:public_contract, true)
      meta(:public_limits, days: [min: 1, max: 90])
      arg(:community, non_null(:string))
      arg(:days, :integer, default_value: 7)
      arg(:dimension, non_null(:analysis_trend_environment_dimension))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.analysis_web_read())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Analysis.analysis_trend_environment/3)
    end

    @desc "One built-in community Analysis location dimension"
    field :analysis_trend_location, :analysis_trend_location_section do
      meta(:public_contract, true)
      meta(:public_limits, days: [min: 1, max: 90])
      arg(:community, non_null(:string))
      arg(:days, :integer, default_value: 7)
      arg(:dimension, non_null(:analysis_trend_location_dimension))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.analysis_web_read())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Analysis.analysis_trend_location/3)
    end

    @desc "UTC weekly traffic cells for built-in community Analysis"
    field :analysis_trend_traffic, :analysis_trend_traffic_section do
      meta(:observation, summary: [:days], feedback: false)
      meta(:public_contract, true)
      meta(:public_limits, days: [min: 1, max: 90])
      arg(:community, non_null(:string))
      arg(:days, :integer, default_value: 7)

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.analysis_web_read())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Analysis.analysis_trend_traffic/3)
    end

    @desc "dashboard theme preset registry"
    field :theme_presets, non_null(list_of(non_null(:dsb_theme_preset_option))) do
      resolve(fn _, _, _ -> {:ok, CMS.list_dashboard_theme_presets()} end)
    end

    @desc "dashboard third-party analytics provider registry"
    field :third_party_analytics_providers,
          non_null(list_of(non_null(:dsb_third_party_analytics_provider))) do
      resolve(fn _, _, _ -> {:ok, CMS.list_dashboard_analytics_providers()} end)
    end

    @desc "Read a Doc's editable copy and current public snapshot."
    field :docs_editor, :docs_editor do
      arg(:community, non_null(:string))
      arg(:article_id, non_null(:id))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Docs.docs_editor/3)
    end

    @desc "Read the editable Docs navigation tree and its revisions."
    field :docs_workspace_tree, :docs_workspace_tree do
      arg(:community, non_null(:string))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Docs.docs_workspace_tree/3)
    end

    @desc "public community docs side tree"
    field :doc_public_tree, :doc_public_tree do
      meta(:public_contract, true)
      meta(:public_access, scope: :public, action: "mcp.content.read", locator: [:community])
      arg(:community, non_null(:string))

      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Docs.doc_public_tree/3)
    end

    @desc "Current authorized Docs publication queue"
    field :docs_publish_queue, :docs_publish_queue do
      arg(:community, non_null(:string))

      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Docs.docs_publish_queue/3)
    end

    @desc "One Article's existing Queue member editor source"
    field :docs_queue_member, :docs_queue_member_editor do
      arg(:community, non_null(:string))
      arg(:article_id, non_null(:id))

      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Docs.docs_queue_member/3)
    end

    @desc "Check whether removing Docs from the Queue discards unique edits"
    field :docs_dequeue_preview, :docs_dequeue_preview do
      arg(:community, non_null(:string))
      arg(:queue_revision, non_null(:integer))
      arg(:article_ids, non_null(list_of(non_null(:id))))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Docs.docs_dequeue_preview/3)
    end

    @desc "Preview a workspace deletion and any Queue-only edits it would discard"
    field :docs_workspace_delete_preview, :docs_workspace_delete_preview do
      arg(:community, non_null(:string))
      arg(:tree_revision, non_null(:integer))
      arg(:queue_revision, non_null(:integer))
      arg(:node_id, non_null(:id))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Docs.docs_workspace_delete_preview/3)
    end

    @desc "public community docs cover"
    field :doc_cover, :doc_cover do
      meta(:public_contract, true)
      meta(:public_access, scope: :public, action: "mcp.content.read", locator: [:community])
      meta(:public_limits, view: [only: [:public]])
      arg(:community, non_null(:string))
      arg(:view, :doc_cover_view, default_value: :public)

      middleware(M.FrontDesk, :community)
      middleware(M.PutCurrentUser)
      resolve(&R.CMS.Docs.doc_cover/3)
    end

    @desc "Look up a community by slug."
    field :community, :community do
      meta(:public_contract, true)
      meta(:public_access, scope: :public, action: "mcp.content.read", locator: [:slug])
      meta(:public_limits, inc_views: [only: [false]])
      # arg(:id, non_null(:id))
      # arg(:title, :string)
      arg(:slug, non_null(:string))
      arg(:inc_views, :boolean, default_value: true)

      resolve(&R.CMS.Communities.community/3)
    end

    @desc "paged assets owned by a community"
    field :paged_community_assets, :community_asset_page do
      arg(:community, non_null(:string))
      arg(:filter, :community_asset_filter)
      pagi()

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.asset_upload())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Assets.paged_community_assets/3)
    end

    @desc "community asset filter stats and storage quota"
    field :community_asset_stats, :community_asset_stats do
      arg(:community, non_null(:string))
      arg(:filter, :community_asset_filter)

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.asset_upload())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Assets.community_asset_stats/3)
    end

    @desc "community asset storage usage"
    field :community_asset_usage, :community_asset_usage do
      arg(:community, non_null(:string))

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.asset_upload())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Assets.community_asset_usage/3)
    end

    @desc "paged article references for one community asset"
    field :community_asset_refs, :article_asset_ref_page do
      arg(:community, non_null(:string))
      arg(:asset_id, non_null(:id))
      pagi()

      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.asset_upload())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Assets.community_asset_refs/3)
    end

    @desc "service-scoped public-read origin metadata for one community asset"
    field :community_asset_origin_info, :community_asset_origin_info do
      arg(:public_ref, non_null(:string))

      middleware(M.ServiceScope, audience: "phoenix:assets-api", scope: "assets:origin:read")
      resolve(&R.CMS.Assets.community_asset_origin_info/3)
    end

    @desc "Service-scoped check for a successfully published Wallpaper Batch"
    field :wallpaper_batch_published, non_null(:boolean) do
      arg(:batch_ref, non_null(:string))

      middleware(M.ServiceScope,
        audience: "phoenix:assets-api",
        scope: "assets:generated-batch:reconcile"
      )

      resolve(&R.CMS.Assets.wallpaper_batch_published/3)
    end

    @desc "Check whether a community name is available."
    field :check_community_name, :community_name_check do
      arg(:slug, non_null(:string))

      middleware(M.Authorize, :login)
      resolve(&R.CMS.Communities.check_community_name/3)
    end

    @desc "communities with pagination info"
    field :paged_communities, :community_page do
      arg(:filter, :communities_filter)
      pagi()

      resolve(&R.CMS.Communities.paged_communities/3)
    end

    @desc "本人在当前社区可选择的公开 Post 站内提醒。"
    field :community_subscription_choice, :community_subscription_choice do
      arg(:community, non_null(:string))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Communities.community_subscription_choice/3)
    end

    @desc "仅分页读取本人当前有权访问的社区订阅。"
    field :paged_own_community_subscriptions, :community_page do
      pagi()
      middleware(M.Authorize, :login)
      resolve(&R.CMS.Communities.paged_own_community_subscriptions/3)
    end

    @desc "paged subscribers of a community"
    field :paged_community_subscribers, :user_page do
      arg(:community, non_null(:string))
      arg(:filter, :user_list_filter)
      pagi()

      resolve(&R.CMS.Communities.paged_community_subscribers/3)
    end

    @desc "get all categories"
    field :categories, non_null(list_of(non_null(:category))) do
      resolve(&R.CMS.Communities.categories/3)
    end

    @desc "get community tag groups"
    field :community_tag_groups, list_of(:community_tag_group) do
      meta(:public_contract, true)
      meta(:public_access, scope: :public, action: "mcp.content.read", locator: [:community])
      meta(:public_limits, thread: [only: [:post, :blog, :changelog, :doc]])
      arg(:community, non_null(:string))
      arg(:thread, :thread, default_value: :post)

      resolve(&R.CMS.Communities.community_tag_groups/3)
    end

    @desc "get community tag stats by community, thread and slug"
    field :community_tag_stats, :community_tag_stat do
      meta(:public_contract, true)
      meta(:public_access, scope: :public, action: "mcp.content.read", locator: [:community])

      meta(:public_limits,
        thread: [only: [:post, :blog, :changelog, :doc]],
        slug: [min: 1, max: 100]
      )

      arg(:community, non_null(:string))
      arg(:thread, non_null(:thread))
      arg(:slug, non_null(:string))

      resolve(&R.CMS.Communities.community_tag_stats/3)
    end

    @desc "Read comment and participant counts for one article."
    field :comments_state, :comments_list_state do
      arg(:article, non_null(:article_path_input))
      arg(:freshkey, :string)

      middleware(M.FrontDesk, :article)
      resolve(&R.CMS.Comments.comments_state/3)
    end

    @desc "Reads current viewer state for up to 100 canonical Article paths; anonymous requests return an empty list"
    field :article_viewer_states, non_null(list_of(non_null(:viewer_article_state))) do
      arg(:paths, non_null(list_of(non_null(:article_path_input))))

      resolve(&R.CMS.ViewTracker.article_viewer_states/3)
    end

    @desc "Read the latest persisted reaction preview after a command under the current public Gate."
    field :reaction_member_preview, non_null(:reaction_member_preview) do
      arg(:article, non_null(:article_path_input))
      arg(:comment_inner_id, :id)
      arg(:type, non_null(:reaction_member_preview_type))
      arg(:emotion, :emotion_type)
      resolve(&R.CMS.Interactions.member_preview/3)
    end

    @desc "Reads the current private Article interaction projection for confirmed-write reconciliation"
    field :article_interaction_states, non_null(list_of(non_null(:article_interaction_state))) do
      arg(:paths, non_null(list_of(non_null(:article_path_input))))

      resolve(&R.CMS.Interactions.article_interaction_states/3)
    end

    @desc "Reads current viewer state for up to 100 canonical Comment references; anonymous requests return an empty list"
    field :comment_viewer_states, non_null(list_of(non_null(:viewer_comment_state))) do
      arg(:article, non_null(:article_path_input))
      arg(:comment_inner_ids, non_null(list_of(non_null(:id))))

      resolve(&R.CMS.Comments.comment_viewer_states/3)
    end

    @desc "Reads up to 100 Comment projections for confirmed-write reconciliation in one request"
    field :comment_reconcile_states, non_null(:comment_reconcile_payload) do
      arg(:article, non_null(:article_path_input))
      arg(:comment_inner_ids, non_null(list_of(non_null(:id))))

      resolve(&R.CMS.Comments.comment_reconcile_states/3)
    end

    @desc "Read one comment by its article path and local comment number."
    field :one_comment, :comment do
      arg(:comment, non_null(:comment_path_input))

      middleware(M.FrontDesk, :comment)
      resolve(&R.CMS.Comments.one_comment/3)
    end

    @desc "Reads only the Comment number, body and body revision for editing"
    field :comment_body, :comment_editor_content do
      meta(:public_contract, true)

      meta(:public_access,
        scope: :public,
        action: "mcp.content.read",
        locator: [:comment, :article, :community]
      )

      meta(:public_limits,
        comment: [
          inner_id: [local_id: true],
          article: [inner_id: [local_id: true], thread: [only: [:post, :blog, :changelog, :doc]]]
        ]
      )

      arg(:comment, non_null(:comment_path_input))
      resolve(&R.CMS.Comments.comment_body/3)
    end

    @desc "Comment Lite page using the shared offset/cursor pagination contract"
    field :comment_page, non_null(:comment_page) do
      meta(:public_contract, true)

      meta(:public_access,
        scope: :public,
        action: "mcp.content.read",
        locator: [:article, :community]
      )

      meta(:public_limits,
        article: [inner_id: [local_id: true], thread: [only: [:post, :blog, :changelog, :doc]]],
        filter: [forbidden: true],
        pagi: [
          only: [:offset, :cursor],
          offset: [
            size: [min: 1, max: 20, required: true],
            page: [min: 1, max: 50],
            config_revision: [min: 0]
          ],
          cursor: [
            first: [min: 1, max: 20, required: true],
            after: [max: 2048],
            config_revision: [min: 0]
          ]
        ]
      )

      arg(:article, non_null(:article_path_input))
      arg(:mode, :comments_mode, default_value: :replies)
      arg(:filter, :comment_page_filter)
      pagi()

      middleware(M.FrontDesk, :article)
      resolve(&R.CMS.Comments.comment_page/3)
    end

    @desc "get paged article comments participants"
    field :paged_comments_participants, :user_page do
      arg(:article, non_null(:article_path_input))
      pagi()

      middleware(M.FrontDesk, :article)
      resolve(&R.CMS.Comments.paged_comments_participants/3)
    end

    @desc "A root comment's flat descendants through the shared Pagi contract"
    field :comment_reply_page, non_null(:comment_reply_page) do
      meta(:public_contract, true)

      meta(:public_access,
        scope: :public,
        action: "mcp.content.read",
        locator: [:comment, :article, :community]
      )

      meta(:public_limits,
        comment: [
          inner_id: [local_id: true],
          article: [inner_id: [local_id: true], thread: [only: [:post, :blog, :changelog, :doc]]]
        ],
        filter: [forbidden: true],
        pagi: [
          only: [:offset, :cursor],
          offset: [
            size: [min: 1, max: 20, required: true],
            page: [min: 1, max: 50],
            config_revision: [min: 0]
          ],
          cursor: [
            first: [min: 1, max: 20, required: true],
            after: [max: 2048],
            config_revision: [min: 0]
          ]
        ]
      )

      arg(:comment, non_null(:comment_path_input))
      arg(:filter, :comment_page_filter)
      pagi()
      middleware(M.FrontDesk, :comment)
      resolve(&R.CMS.Comments.comment_reply_page/3)
    end

    @desc "mentions created by an artiment"
    field :mentions, non_null(:artiment_mention_page) do
      arg(:community, non_null(:string))
      arg(:source, non_null(:mentions_graph_locator_input))
      arg(:after, :string)
      arg(:first, :integer, default_value: 20)

      resolve(&R.CMS.ArtimentMentions.mentions/3)
    end

    @desc "artiments mentioning an internal target"
    field :mentioned_by, non_null(:artiment_mention_page) do
      arg(:community, non_null(:string))
      arg(:target, non_null(:mention_target_input))
      arg(:after, :string)
      arg(:first, :integer, default_value: 20)

      resolve(&R.CMS.ArtimentMentions.mentioned_by/3)
    end

    @desc "Pages mention relationships around a focused resource in a community."
    field :mentions_graph, non_null(:mentions_graph_page) do
      arg(:community, non_null(:string))
      arg(:focus, non_null(:mentions_graph_locator_input))
      arg(:after, :string)
      arg(:first, :integer, default_value: 20)
      resolve(&R.CMS.ArtimentMentions.mentions_graph/3)
    end

    @desc "Reads Artiment title, URL and body status by stable resource identity"
    field :artiment_status, :artiment_status do
      arg(:community, non_null(:string))
      arg(:locator, non_null(:artiment_status_input))
      resolve(&R.CMS.ArtimentStatus.read/3)
    end

    @desc "Pages article comments associated with a focused mention graph resource."
    field :mentions_graph_article_comments, non_null(:mentions_graph_article_comments_page) do
      arg(:community, non_null(:string))
      arg(:focus, non_null(:mentions_graph_locator_input))
      arg(:after, :string)
      arg(:first, :integer, default_value: 20)
      resolve(&R.CMS.ArtimentMentions.mentions_graph_article_comments/3)
    end

    @desc "search communities by title"
    field :search_communities, non_null(list_of(non_null(:community))) do
      arg(:title, non_null(:string))
      arg(:category, :string)

      resolve(&R.CMS.Search.search_communities/3)
    end

    @desc "Scheduled rows overlapping a UTC window, or a separate page of unscheduled Tickets."
    field :ticket_timeline, non_null(:ticket_timeline_page) do
      meta(:public_contract, true)
      meta(:public_access, scope: :public, action: "mcp.content.read", locator: [:community])

      meta(:public_limits,
        window: [start: :window_start, stop: :window_end, days: 90],
        filter: [forbidden: true],
        pagi: [
          only: [:offset],
          offset: [
            only: [:size, :page],
            size: [min: 1, max: 20, required: true],
            page: [min: 1, max: 50]
          ]
        ]
      )

      arg(:community, non_null(:string))
      arg(:window_start, non_null(:datetime))
      arg(:window_end, non_null(:datetime))
      arg(:unscheduled, :boolean, default_value: false)
      arg(:filter, :ticket_filter)
      pagi(CMS.ticket_default_page_size())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.timeline/3)
    end

    @desc "Incoming and outgoing edges visible in the Ticket workbench."
    field :ticket_dependencies_internal, non_null(list_of(non_null(:ticket_dependency))) do
      meta(:public_contract, true)

      meta(:public_access,
        scope: :community,
        action: "ticket.read_internal",
        locator: [:community]
      )

      meta(:public_limits, id: [uuid: true])
      arg(:community, non_null(:string))
      arg(:id, non_null(:id))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.dependencies/3)
    end

    @desc "The complete public board and its distinct feedback participants."
    field :ticket_board_feedback, non_null(:ticket_board_feedback) do
      meta(:public_contract, true)
      meta(:public_access, scope: :public, action: "mcp.content.read", locator: [:community])
      arg(:community, non_null(:string))
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.board_feedback/3)
    end

    @desc "Public feedback sources in the requested scope."
    field :ticket_feedback_sources, non_null(:feedback_source_page) do
      meta(:public_contract, true)
      meta(:public_access, scope: :public, action: "mcp.content.read", locator: [:community])

      meta(:public_limits,
        ticket_number: [min: 1],
        pagi: [
          only: [:offset],
          offset: [
            only: [:size, :page],
            size: [min: 1, max: 20, required: true],
            page: [min: 1, max: 50]
          ]
        ]
      )

      arg(:community, non_null(:string))
      arg(:ticket_number, :integer)
      pagi()
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.feedback_sources/3)
    end

    @desc "查询获授权来源的互动名单。"
    field :ticket_feedback_participants, non_null(:feedback_participant_page) do
      arg(:community, non_null(:string))
      arg(:ticket_number, :integer)
      arg(:source, :feedback_source_input)
      arg(:reason, :feedback_reason)
      pagi()
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.feedback_participants/3)
    end

    @desc "Public feedback participant sources in the requested scope."
    field :ticket_feedback_participant_sources, non_null(:feedback_source_page) do
      arg(:community, non_null(:string))
      arg(:ticket_number, :integer)
      arg(:source, :feedback_source_input)
      arg(:user_ref, non_null(:id))
      pagi()
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.feedback_participant_sources/3)
    end

    @desc "Public feedback source tickets in the requested scope."
    field :ticket_feedback_source_tickets, non_null(:feedback_ticket_page) do
      meta(:public_contract, true)
      meta(:public_access, scope: :public, action: "mcp.content.read", locator: [:community])

      meta(:public_limits,
        source: [source_ref: [min: 1, max: 128]],
        pagi: [
          only: [:offset],
          offset: [
            only: [:size, :page],
            size: [min: 1, max: 20, required: true],
            page: [min: 1, max: 50]
          ]
        ]
      )

      arg(:community, non_null(:string))
      arg(:source, non_null(:feedback_source_input))
      pagi()
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.feedback_source_tickets/3)
    end

    @desc "Public User Ticket Kanban columns"
    field :ticket_kanban, non_null(:ticket_kanban_columns) do
      meta(:public_contract, true)
      meta(:public_access, scope: :public, action: "mcp.content.read", locator: [:community])

      meta(:public_limits,
        pagi: [
          only: [:offset],
          offset: [
            only: [:size, :page],
            size: [min: 1, max: 20, required: true],
            page: [min: 1, max: 50]
          ]
        ]
      )

      arg(:community, non_null(:string))
      pagi(CMS.ticket_default_page_size())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.grouped_public/3)
    end

    @desc "Internal User Ticket Kanban columns"
    field :ticket_kanban_internal, non_null(:ticket_kanban_columns) do
      meta(:public_contract, true)

      meta(:public_access,
        scope: :community,
        action: "ticket.read_internal",
        locator: [:community]
      )

      meta(:public_limits,
        filter: [only: [:type, :status]],
        pagi: [
          only: [:offset],
          offset: [
            only: [:size, :page],
            size: [min: 1, max: 20, required: true],
            page: [min: 1, max: 50]
          ]
        ]
      )

      arg(:community, non_null(:string))
      arg(:filter, :ticket_filter)
      pagi(CMS.ticket_default_page_size())
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.grouped_internal/3)
    end

    @desc "One public User Ticket page"
    field :ticket_page, non_null(:ticket_page) do
      meta(:public_contract, true)
      meta(:public_access, scope: :public, action: "mcp.content.read", locator: [:community])

      meta(:public_limits,
        filter: [forbidden: true],
        pagi: [
          only: [:offset],
          offset: [
            only: [:size, :page],
            size: [min: 1, max: 20, required: true],
            page: [min: 1, max: 50]
          ]
        ]
      )

      arg(:community, non_null(:string))
      arg(:filter, :ticket_filter)
      pagi(CMS.ticket_default_page_size())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.page_public/3)
    end

    @desc "One internal User Ticket page"
    field :ticket_page_internal, non_null(:ticket_page) do
      meta(:public_contract, true)

      meta(:public_limits,
        filter: [only: [:type, :status]],
        pagi: [
          only: [:offset],
          offset: [
            only: [:size, :page],
            size: [min: 1, max: 20, required: true],
            page: [min: 1, max: 50]
          ]
        ]
      )

      arg(:community, non_null(:string))
      arg(:filter, :ticket_filter)
      pagi(CMS.ticket_default_page_size())
      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.ticket_read_internal())
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.page_internal/3)
    end

    @desc "One public User Ticket by Community-shared number"
    field :ticket, :ticket do
      meta(:public_contract, true)
      meta(:public_access, scope: :public, action: "mcp.content.read", locator: [:community])
      meta(:public_limits, inner_id: [min: 1])
      arg(:community, non_null(:string))
      arg(:inner_id, non_null(:integer))
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.public_ticket/3)
    end

    @desc "One internal User, Worker or Case Ticket"
    field :ticket_internal, :ticket do
      meta(:public_contract, true)

      meta(:public_access,
        scope: :community,
        action: "ticket.read_internal",
        locator: [:community]
      )

      meta(:public_limits, id: [uuid: true])
      arg(:community, non_null(:string))
      arg(:id, non_null(:id))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.internal_ticket/3)
    end

    @desc "Internally visible User Tickets linked to one Post"
    field :post_ticket_links_internal, non_null(list_of(non_null(:ticket))) do
      meta(:public_contract, true)

      meta(:public_access,
        scope: :community,
        action: "ticket.read_internal",
        locator: [:community]
      )

      meta(:public_limits, post_id: [uuid: true])
      arg(:community, non_null(:string))
      arg(:post_id, non_null(:id))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.linked_to_post_internal/3)
    end

    @desc "Internal Ticket title prefix search"
    field :ticket_search, non_null(:ticket_page) do
      meta(:public_contract, true)

      meta(:public_access,
        scope: :community,
        action: "ticket.read_internal",
        locator: [:community]
      )

      meta(:public_limits,
        query: [min: 1, max: 120, nonblank: true],
        pagi: [
          only: [:offset],
          offset: [
            only: [:size, :page],
            size: [min: 1, max: 20, required: true],
            page: [min: 1, max: 50]
          ]
        ]
      )

      arg(:community, non_null(:string))
      arg(:query, non_null(:string))
      arg(:type, :ticket_type_enum)
      pagi(CMS.ticket_default_page_size())
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.search_internal/3)
    end

    @desc "Batched public Ticket progress for a Post page"
    field :post_ticket_progress, non_null(list_of(non_null(:post_ticket_progress))) do
      arg(:community, non_null(:string))
      arg(:post_inner_ids, non_null(list_of(non_null(:integer))))
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Tickets.post_progress/3)
    end

    @desc "get open graph info by url"
    field :open_graph_info, :open_graph do
      arg(:url, non_null(:string))

      middleware(M.Authorize, :login)
      resolve(&R.CMS.OpenGraph.open_graph_info/3)
    end

    @desc "Article Lite page using the shared offset/cursor pagination contract"
    field :post_page, non_null(:post_page) do
      meta(:public_contract, true)

      meta(:public_access,
        scope: :public,
        action: "mcp.content.read",
        locator: [:filter, :community]
      )

      meta(:public_limits,
        thread: [only: [:post]],
        filter: [
          required: true,
          only: [:community, :when, :order, :community_tag],
          community_tag: [min: 1, max: 100]
        ],
        pagi: [
          only: [:offset, :cursor],
          offset: [
            size: [min: 1, max: 20, required: true],
            page: [min: 1, max: 50],
            config_revision: [min: 0]
          ],
          cursor: [
            first: [min: 1, max: 20, required: true],
            after: [max: 2048],
            config_revision: [min: 0]
          ]
        ]
      )

      pagi()
      arg(:filter, :post_filter)
      arg(:thread, :post_thread, default_value: :post)

      resolve(&R.CMS.Articles.article_page/3)
    end

    @desc "Changelog Lite page using the shared offset/cursor pagination contract"
    field :changelog_page, non_null(:changelog_page) do
      meta(:public_contract, true)

      meta(:public_access,
        scope: :public,
        action: "mcp.content.read",
        locator: [:filter, :community]
      )

      meta(:public_limits,
        thread: [only: [:changelog]],
        filter: [
          required: true,
          only: [:community, :when, :order, :community_tag],
          community_tag: [min: 1, max: 100]
        ],
        pagi: [
          only: [:offset, :cursor],
          offset: [
            size: [min: 1, max: 20, required: true],
            page: [min: 1, max: 50],
            config_revision: [min: 0]
          ],
          cursor: [
            first: [min: 1, max: 20, required: true],
            after: [max: 2048],
            config_revision: [min: 0]
          ]
        ]
      )

      pagi()
      arg(:filter, :changelog_filter)
      arg(:thread, :changelog_thread, default_value: :changelog)

      resolve(&R.CMS.Articles.article_page/3)
    end

    @desc "Blog Lite page using the shared pagination contract"
    field :blog_page, non_null(:blog_page) do
      meta(:public_contract, true)

      meta(:public_access,
        scope: :public,
        action: "mcp.content.read",
        locator: [:filter, :community]
      )

      meta(:public_limits,
        thread: [only: [:blog]],
        filter: [
          required: true,
          only: [:community, :when, :order, :community_tag],
          community_tag: [min: 1, max: 100]
        ],
        pagi: [
          only: [:offset, :cursor],
          offset: [
            size: [min: 1, max: 20, required: true],
            page: [min: 1, max: 50],
            config_revision: [min: 0]
          ],
          cursor: [
            first: [min: 1, max: 20, required: true],
            after: [max: 2048],
            config_revision: [min: 0]
          ]
        ]
      )

      pagi()
      arg(:filter, :article_page_filter)
      arg(:thread, :blog_thread, default_value: :blog)
      resolve(&R.CMS.Articles.article_page/3)
    end

    @desc "Doc Lite page using the shared pagination contract"
    field :doc_page, non_null(:doc_page) do
      meta(:public_contract, true)

      meta(:public_access,
        scope: :public,
        action: "mcp.content.read",
        locator: [:filter, :community]
      )

      meta(:public_limits,
        thread: [only: [:doc]],
        filter: [
          required: true,
          only: [:community, :when, :order, :community_tag],
          community_tag: [min: 1, max: 100]
        ],
        pagi: [
          only: [:offset, :cursor],
          offset: [
            size: [min: 1, max: 20, required: true],
            page: [min: 1, max: 50],
            config_revision: [min: 0]
          ],
          cursor: [
            first: [min: 1, max: 20, required: true],
            after: [max: 2048],
            config_revision: [min: 0]
          ]
        ]
      )

      pagi()
      arg(:filter, :article_page_filter)
      arg(:thread, :doc_thread, default_value: :doc)
      resolve(&R.CMS.Articles.article_page/3)
    end

    @desc "Search Article and Comment content through the unified Artiment index"
    field :search_artiments, non_null(:search_artiment_page) do
      arg(:query, non_null(:search_artiments_query_input))
      pagi()

      resolve(&R.CMS.Search.search_artiments/3)
    end

    article_reacted_users_query(:upvote, &R.CMS.Interactions.upvoted_users/3)
    article_reacted_users_query(:collect, &R.CMS.Interactions.collected_users/3)

    article_queries()
  end
end
