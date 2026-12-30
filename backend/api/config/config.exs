# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.
import Config

config :phoenix, :filter_parameters, ["password", "credential", "variables"]

config :absinthe, Absinthe.Logger,
  filter_variables: ["token", "password", "credential", "codeVerifier", "nonce", "ref", "Ref"]

# General application configuration
config :groupher_server, ecto_repos: [GroupherServer.Repo]
config :groupher_server, env: config_env()
config :groupher_server, :allow_test_service_auth, false
config :groupher_server, :cms_review_report_threshold, 3

config :groupher_server,
       :view_tracker_pepper,
       System.get_env("VIEW_TRACKER_PEPPER", "development-view-tracker-pepper")

config :groupher_server,
       :view_tracker_cookie_secret,
       System.get_env("VIEW_TRACKER_COOKIE_SECRET", "development-view-tracker-cookie-secret")

config :groupher_server,
       :view_tracker_cookie_previous_secret,
       System.get_env("VIEW_TRACKER_COOKIE_PREVIOUS_SECRET")

# Confirmation is an identity/version envelope, not a document transport.
config :groupher_server, :command_confirmation_max_bytes, 64 * 1024

config :groupher_server, GroupherServer.CMS.ViewTracker.Config,
  human_dedupe_window_seconds: 600,
  agent_dedupe_window_seconds: 600,
  cleanup_safety_margin_seconds: 86_400,
  cleanup_batch_size: 500,
  cleanup_row_budget: 50_000,
  cleanup_time_budget_ms: 25_000

config :groupher_server, GroupherServer.Accounts.ProfileViewTracker.Config,
  human_dedupe_window_seconds: 600,
  agent_dedupe_window_seconds: 600,
  cleanup_safety_margin_seconds: 86_400,
  cleanup_batch_size: 500,
  cleanup_row_budget: 50_000,
  cleanup_time_budget_ms: 25_000

config :groupher_server, GroupherServer.Analysis.Config,
  metric_event_retention_days: 90,
  hourly_metric_retention_months: 13,
  aggregation_batch_size: 100,
  aggregation_max_batches_per_queue: 10,
  aggregation_snooze_seconds: 5,
  retention_batch_size: 500,
  retention_max_batches: 100,
  retention_snooze_seconds: 5

config :groupher_server, :web_analysis,
  website_id: nil,
  api_token: nil,
  timeout: 4000

config :groupher_server, :web_analysis_policy, provision_on_community_create: true

config :groupher_server, GroupherServer.Repo,
  after_connect: {Postgrex, :query!, ["SET TIME ZONE 'UTC'", []]},
  migration_timestamps: [type: :timestamptz]

config :absinthe, schema: GroupherServerWeb.Schema

# Configures the endpoint
config :groupher_server, GroupherServerWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: GroupherServerWeb.ErrorHTML, json: GroupherServerWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: GroupherServer.PubSub

# Configures Elixir's Logger
config :groupher_server, :logger_retention_days, 30
config :groupher_server, :logger_read_audit_retention_days, 30

config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [
    :http_request_id,
    :mcp_request_id,
    :job_id,
    :attempt,
    :platform,
    :index,
    :task_id,
    :method,
    :path,
    :reason,
    :receipt_id,
    :command,
    :confirmation_bytes,
    :community_id,
    :public_cache
  ]

config :phoenix, :json_library, Jason

config :groupher_server, :mix_test_watch,
  exclude: [~r/docs\/.*/E, ~r/deps\/.*/E, ~r/mix.exs/E],
  clear: true

config :pre_commit, commands: ["format"], verbose: false
# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.

config :groupher_server, :general,
  site_host: "https://groupher.com",
  page_size: 30,
  inner_page_size: 5,
  community_default_threads: [:post, :kanban, :changelog, :doc, :about],
  # today is not include
  community_contribute_days: 30,
  user_contribute_months: 6,
  default_subscribed_communities: 20,
  publish_throttle_interval_minutes: 3,
  publish_throttle_hour_limit: 20,
  publish_throttle_day_limit: 30,
  # membership
  senior_amount_threshold: 51.2,
  # user achievements
  user_achieve_upvote_weight: 1,
  user_achieve_watch_weight: 1,
  user_achieve_collect_weight: 2,
  user_achieve_follow_weight: 3,
  # others
  # 在这个时间段内，多条提醒消息将被合并为一条
  notify_group_interval_hour: 1

config :groupher_server, :article,
  min_length: 10,
  max_length: 20_000,
  # NOTE: do not change unless you know what you are doing
  threads: [:post, :blog, :changelog, :doc],
  # in this period, paged articles will sort front if non-article-author commented
  # 在此时间段内，一旦有非文章作者的用户评论，该文章就会排到前面
  active_period_days: %{
    default: 10,
    changelog: 20,
    doc: 20
    # post: 10,
    # job: 10,
    # ...
  },
  # record count in article meta
  max_upvoted_users_count: 8,

  # NOTE: if you want to add/remove emotion, just edit the list below
  # and migrate the field to table "articles_users_emotions"
  emotions: [
    :upvote,
    :downvote,
    :beer,
    :heart,
    :biceps,
    :orz,
    :confused,
    :pill,
    :popcorn
  ],
  # NOTE: if you want to add/remove emotion, just edit the list below
  # and migrate the field to table "articles_comments_users_emotions"
  comment_emotions: [
    :downvote,
    :beer,
    :heart,
    :biceps,
    :orz,
    :confused,
    :pill,
    :popcorn
  ],
  emotions_whitelist: [
    :upvote,
    :downvote,
    :beer,
    :heart,
    :biceps,
    :orz,
    :confused,
    :pill,
    :popcorn
  ],
  default_thread_emotions: %{
    post: [:upvote, :downvote, :beer, :heart, :biceps, :orz, :confused, :pill, :popcorn],
    blog: [:upvote, :downvote, :beer, :heart, :biceps, :orz, :confused, :pill, :popcorn],
    changelog: [:upvote, :downvote, :beer, :heart, :biceps, :orz, :confused, :pill, :popcorn],
    doc: [:upvote, :downvote, :beer, :heart, :biceps, :orz, :confused, :pill, :popcorn],
    post_comment: [:downvote, :beer, :heart, :biceps, :orz, :confused, :pill, :popcorn],
    blog_comment: [:downvote, :beer, :heart, :biceps, :orz, :confused, :pill, :popcorn],
    changelog_comment: [:downvote, :beer, :heart, :biceps, :orz, :confused, :pill, :popcorn],
    doc_comment: [:downvote, :beer, :heart, :biceps, :orz, :confused, :pill, :popcorn]
  },
  digest_length: 150,
  archive_threshold: %{
    # for post, blog, will be archive after 3 months by default
    default: [months: -3]
    # changelog: [years: -99]
  }

config :groupher_server, GroupherServerWeb.Gettext, default_locale: "zh_CN", locales: ~w(en zh_CN)

config :groupher_server, :cloud_assets,
  static_icon: "https://cps-oss.oss-cn-shanghai.aliyuncs.com/icons/static"

# 仅在排空在途导入后调整。每次尝试从登记时刻起算，领取和回调不续期。
config :groupher_server, :docs_import_execution,
  analyze_seconds: 900,
  apply_seconds: 1200

config :groupher_server, :docs_import_http,
  assets: [receive_timeout: 10_000, connect_options: [timeout: 3_000]],
  dispatch: [receive_timeout: 5_000, connect_options: [timeout: 3_000]]

config :groupher_server, :site_favicon_adapter, Helper.SiteFavicon

# Search 单次请求的总时限，单位为毫秒。领域查询沿用 Repo 配置。
config :groupher_server, :search_request_duration, 2_000

config :groupher_server, :search_artiments,
  platform: GroupherServer.CMS.SearchArtiments.Algolia,
  queue: GroupherServer.CMS.SearchArtiments.ObanQueue,
  algolia: [
    application_id: nil,
    search_api_key: nil,
    admin_api_key: nil,
    index_name: "groupher_artiments_v1",
    max_plain_text_bytes: 7_000
  ]

config :groupher_server, GroupherServer.CMS.Interactions.Config, latest_users_limit: 5

config :groupher_server, :cache,
  pool: %{
    common: %{
      name: :common,
      size: 5000,
      seconds: 10 * 60
    },
    user_login: %{
      name: :user_login,
      size: 10_000,
      seconds: 10_080 * 60
    },
    frontdesk_user: %{
      name: :frontdesk_user,
      size: 10_000,
      seconds: 60 * 60
    },
    snapshot: %{
      name: :snapshot,
      size: 50_000,
      seconds: 5 * 60
    },
    online_status: %{
      name: :online_status,
      size: 30,
      seconds: 25
    }
  }

# cron-like job scheduler
config :groupher_server, Helper.Scheduler,
  jobs: [
    # Every midnight
    {"@daily", {Helper.Scheduler, :clear_all_cache, []}},
    {"@daily", {Helper.Scheduler, :archive_artiments, []}},
    {"17 * * * *", {Helper.Scheduler, :purge_expired_trash, []}},
    {"27 * * * *", {Helper.Scheduler, :purge_expired_oauth_flows, []}},
    online_status: [
      # Runs every 20 seconds
      schedule: {:extended, "*/20"},
      task: {Helper.Scheduler, :gather_online_status, []}
    ]
  ]

config :tesla,
  adapter: {Tesla.Adapter.Finch, name: GroupherServer.Finch},
  disable_deprecated_builder_warning: true

config :groupher_server, GroupherServer.CMS.Outbox.ScheduleConfig,
  outbox_schedule_stale_after_seconds: 300

config :groupher_server, Oban,
  engine: Oban.Engines.Basic,
  repo: GroupherServer.Repo,
  plugins: [
    {Oban.Plugins.Lifeline, rescue_after: :timer.minutes(3)},
    {Oban.Plugins.Pruner, max_age: {7, :day}},
    {Oban.Plugins.Cron,
     crontab: [
       {"*/15 * * * *", GroupherServer.Jobs.ExpireCommunityApplications},
       {"*/15 * * * *", GroupherServer.Jobs.ExpireCommunityApplicationLogoUploads},
       {"*/15 * * * *", GroupherServer.Jobs.ReleaseExpiredCommunitySlugClaims},
       {"*/15 * * * *", GroupherServer.Jobs.WallpaperLifecycle},
       {"0 * * * *", GroupherServer.Jobs.ViewDedupeCleanup},
       {"5 * * * *", GroupherServer.Jobs.ProfileViewDedupeCleanup},
       {"10 * * * *", GroupherServer.Jobs.WidgetQuotaCleanup},
       {"*/15 * * * *", GroupherServer.Jobs.ExpireWidgetUploads},
       {"10 * * * *", GroupherServer.Jobs.McpQuotaCleanup},
       {"* * * * *", GroupherServer.Jobs.ArticleInsightsAggregation},
       {"@daily", GroupherServer.Jobs.ArticleInsightsRetention},
       {"@daily", GroupherServer.Jobs.CMSArtimentReviewRetention},
       {"@daily", GroupherServer.Jobs.CommandReceiptRetention},
       {"@daily", GroupherServer.Jobs.CommunityLoggerRetention},
       {"*/5 * * * *", GroupherServer.Jobs.CommunityFindings},
       {"*/5 * * * *", GroupherServer.Jobs.ApiFindings},
       {"@daily", GroupherServer.Jobs.McpCallRetention},
       {"*/15 * * * *", GroupherServer.Jobs.McpFindings},
       {"* * * * *", GroupherServer.Jobs.CMSOutboxScheduleCheck}
     ]}
  ],
  queues: [
    default: 10,
    search: 5,
    snapshot: 5,
    ticket_feedback: 3,
    cms_outbox: 5,
    interaction_dispatch: 1,
    interaction_stats: 2,
    interaction_preview: 1,
    interaction_effects: 2,
    cloudflare_purge: 2,
    public_cache: 1,
    press: 5,
    community_application: 5,
    community_setup: 5,
    cms_review: 5
  ]

config :groupher_server, GroupherServer.PublicCache.DeliveryConfig,
  timeout_ms: 5_000,
  max_attempts: 8,
  retry_base_delay_seconds: 1,
  max_retry_delay_seconds: 60,
  max_tags_per_request: 100,
  delivery_lease_seconds: 120,
  pending_slo_seconds: 600

import_config "#{config_env()}.exs"

if File.exists?("config/#{config_env()}.secret.exs") do
  import_config "#{config_env()}.secret.exs"
end

secondary_dev? =
  config_env() == :dev and
    not is_nil(GroupherLinkedCheckoutGuard.resolve!(Path.expand("../../..", __DIR__), :dev))

if secondary_dev? do
  # A secondary checkout must not index or provision against shared services,
  # even if a local secret config contains credentials from another environment.
  config :groupher_server, :search_artiments,
    platform: GroupherServer.CMS.SearchArtiments.Disabled

  config :groupher_server, :web_analysis_policy, provision_on_community_create: false
end

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.17.11",
  groupher_server: [
    args:
      ~w(js/app.js --bundle --target=es2017 --outdir=../priv/static/assets --external:/fonts/* --external:/images/*),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => Path.expand("../deps", __DIR__)}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "3.4.0",
  groupher_server: [
    args: ~w(
      --config=tailwind.config.js
      --input=css/app.css
      --output=../priv/static/assets/app.css
    ),
    cd: Path.expand("../assets", __DIR__)
  ]
