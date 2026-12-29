import { ONE_LINK_GROUP, TW_CARD } from '~/const/dashboard'
import { DSB_MONITOR_ROUTE } from '~/const/monitor-route'
import { DSB_ALIAS_ROUTE, DSB_COVERS, DSB_ROUTE } from '~/const/route'
import { PRESET_FIELD } from '~/const/theme_preset'
import type { TDsbEditableFieldKey, TDsbFieldMap } from '~/spec'

import type { TDsbMenu } from './spec'

export { SEO_KEYS } from '~/const/seo'

export const DASHBOARD_SIDE_MENU_STICKY_OFFSET = 36

const DSB_DOC_SIDE_MENU = {
  EXPANDED_BODY_TOP: 'mt-2',
  COLLAPSED_TOGGLE_TOP: 'mt-7',
  COLLAPSED_BODY_TOP: 'mt-15',
} as const

const DSB_DOC_TABS = {
  ROW: 'min-h-12',
  EXPANDED_TOP: '-mt-2',
  COLLAPSED_TOP: '-mt-7',
  EXPANDED_TO_BODY_GAP: 'mt-7',
  COLLAPSED_TO_BODY_GAP: 'mt-8',
} as const

// Shared vertical anchors for the dashboard docs workspace. Keep these values
// semantic so the submenu, tabs, and editor body move as one layout.
export const DSB_DOC = {
  HEADER_ROW: 'h-10',
  SIDE_MENU: DSB_DOC_SIDE_MENU,
  TABS: DSB_DOC_TABS,
  EDITOR_LAYOUT: {
    withoutTabs: {
      expanded: {
        tabsOffset: null,
        bodyTopGap: DSB_DOC_SIDE_MENU.EXPANDED_BODY_TOP,
      },
      collapsed: {
        tabsOffset: null,
        bodyTopGap: DSB_DOC_SIDE_MENU.COLLAPSED_BODY_TOP,
      },
    },
    withTabs: {
      expanded: {
        tabsOffset: DSB_DOC_TABS.EXPANDED_TOP,
        bodyTopGap: DSB_DOC_TABS.EXPANDED_TO_BODY_GAP,
      },
      collapsed: {
        tabsOffset: DSB_DOC_TABS.COLLAPSED_TOP,
        bodyTopGap: DSB_DOC_TABS.COLLAPSED_TO_BODY_GAP,
      },
    },
  },
  COLLAPSED_MENU_OFFSET: '-translate-y-1',
} as const

export const DSB_MENU_ICON = {
  BASIC: 'basic',
  CMS: 'cms',
  MONITORING: 'monitoring',
  ANALYSIS: 'analysis',
  BIND: 'bind',
} as const

// Keep these keys aligned with ordinary dashboard layout state.
// Theme preset keys are included in dashboard draft state, but persisted through
// dedicated theme mutations instead of updateDashboardLayout.
export const LAYOUT_FIELD = {
  POST_LAYOUT: 'postLayout',
  KANBAN_LAYOUT: 'kanbanLayout',
  KANBAN_CARD_LAYOUT: 'kanbanCardLayout',
  KANBAN_BOARDS: 'kanbanBoards',
  KANBAN_BG_COLORS: 'kanbanBgColors',
  DOC_COVER_LAYOUT: 'docCoverLayout',
  DOC_FAQ_LAYOUT: 'docFaqLayout',
  BRAND_LAYOUT: 'brandLayout',
  TAG_LAYOUT: 'tagLayout',
  INLINE_TAG_LAYOUT: 'inlineTagLayout',
  AVATAR_LAYOUT: 'avatarLayout',
  COMMUNITY_LAYOUT: 'communityLayout',
  NAV_ACTIVE_LAYOUT: 'navActiveLayout',
  HEADER_LAYOUT: 'headerLayout',
  FOOTER_LAYOUT: 'footerLayout',
  TOPBAR_ENABLED: 'topbarEnabled',
  TOPBAR_BG: 'topbarBg',
  TOPBAR_BG_CUSTOM_COLOR: 'topbarBgCustomColor',
  BROADCAST_LAYOUT: 'broadcastLayout',
  BROADCAST_ARTICLE_LAYOUT: 'broadcastArticleLayout',
  BROADCAST_BG: 'broadcastBg',
  BROADCAST_CUSTOM_BG: 'broadcastCustomBg',
  BROADCAST_ARTICLE_BG: 'broadcastArticleBg',
  BROADCAST_ARTICLE_CUSTOM_BG: 'broadcastArticleCustomBg',
  BROADCAST_ARTICLE_ENABLE: 'broadcastArticleEnable',
  CHANGELOG_LAYOUT: 'changelogLayout',
  OVERLAY_DARK: 'overlayDark',
} as const

export const FIELD = {
  ...LAYOUT_FIELD,
  ...PRESET_FIELD,
  ENABLE: 'enable',
  BASE_INFO: 'baseInfo',
  CITY: 'city',
  TECHSTACK: 'techstack',
  MEDIA_REPORTS: 'mediaReports',
  THIRD_PARTY_ANALYTICS: 'thirdPartyAnalytics',
  SEO: 'seo',
  SOCIAL_LINKS: 'socialLinks',
  HEADER_LINKS: 'headerLinks',
  FOOTER_LINKS: 'footerLinks',
  FOOTER_ONELINE_LINKS: 'footerOnelineLinks',
  DOC_FAQ: 'docFaq',
  NAME_ALIAS: 'nameAlias',
  BROADCAST_ENABLE: 'broadcastEnable',
} as const

export const FAQ_STORE_FIELDS: readonly TDsbEditableFieldKey[] = [FIELD.DOC_FAQ]
export const CMS_MENU: TDsbMenu = {
  CONTENT: {
    title: 'dsb.workspace.content',
    icon: DSB_MENU_ICON.CMS,
    overviewSlug: DSB_COVERS.CMS,
    initFold: false,
    children: [
      { icon: 'posts', title: 'dsb.menu.post', slug: DSB_ROUTE.POST },
      { icon: 'kanban', title: 'dsb.appearance.kanban', slug: DSB_ROUTE.KANBAN },
      { icon: 'changelog', title: 'dsb.menu.changelog', slug: DSB_ROUTE.CHANGELOG },
      { icon: 'docs', title: 'dsb.menu.doc', slug: DSB_ROUTE.DOC },
    ],
  },
  LIBRARY: {
    title: 'dsb.workspace.library',
    icon: DSB_MENU_ICON.CMS,
    overviewSlug: DSB_ROUTE.ASSETS,
    initFold: false,
    children: [
      { icon: 'content', title: 'dsb.menu.assets', slug: DSB_ROUTE.ASSETS },
      { icon: 'tags', title: 'dsb.menu.tags', slug: DSB_ROUTE.TAGS },
    ],
  },
  TOOLS: {
    title: 'dsb.workspace.tools',
    icon: DSB_MENU_ICON.CMS,
    overviewSlug: DSB_ROUTE.BROADCAST,
    initFold: false,
    children: [
      { icon: 'broadcast', title: 'dsb.menu.broadcast', slug: DSB_ROUTE.BROADCAST },
      { icon: 'content', title: 'dsb.workspace.import_export', slug: 'import-export' },
    ],
  },
}

export const HOME_MENU: TDsbMenu = {
  ALERT: {
    title: 'dsb.menu.alert_wall',
    icon: DSB_MENU_ICON.BASIC,
    overviewSlug: DSB_ROUTE.REVIEW,
    initFold: false,
    children: [
      { icon: 'content', title: 'dsb.workspace.review', slug: DSB_ROUTE.REVIEW },
      { icon: 'content', title: 'dsb.settings.review_queue', slug: 'review-queue' },
    ],
  },
}

export const INSIGHTS_MENU: TDsbMenu = {
  ANALYSIS: {
    title: 'dsb.menu.analysis',
    icon: DSB_MENU_ICON.ANALYSIS,
    overviewSlug: DSB_ROUTE.ANALYSIS,
    initFold: false,
    children: [
      { icon: 'overview', title: 'monitor.overview', slug: DSB_ROUTE.ANALYSIS },
      { icon: 'trend', title: 'dsb.menu.trend', slug: DSB_ROUTE.TREND },
    ],
  },
  MONITORING: {
    title: 'monitor.title',
    icon: DSB_MENU_ICON.MONITORING,
    overviewSlug: DSB_MONITOR_ROUTE.OVERVIEW,
    initFold: false,
    children: [
      {
        icon: 'overview',
        title: 'monitor.overview',
        slug: DSB_MONITOR_ROUTE.OVERVIEW,
        exact: true,
      },
      { icon: 'content', title: 'monitor.logs', slug: DSB_MONITOR_ROUTE.LOGS, exact: true },
      { icon: 'content', title: 'monitor.mcp', slug: DSB_MONITOR_ROUTE.MCP, exact: true },
      { icon: 'content', title: 'monitor.api', slug: DSB_MONITOR_ROUTE.API, exact: true },
    ],
  },
  HISTORY: {
    title: 'dsb.workspace.history',
    icon: DSB_MENU_ICON.BASIC,
    overviewSlug: 'activity',
    initFold: false,
    children: [{ icon: 'content', title: 'dsb.activity.title', slug: 'activity' }],
  },
}

export const SETTINGS_MENU: TDsbMenu = {
  GENERAL: {
    title: 'dsb.workspace.general',
    icon: DSB_MENU_ICON.BASIC,
    overviewSlug: DSB_ROUTE.INFO,
    initFold: false,
    children: [
      { icon: 'basicInfo', title: 'dsb.menu.basic_info', slug: DSB_ROUTE.INFO },
      { icon: 'appearance', title: 'dsb.pagi.browsing', slug: DSB_ROUTE.BROWSING },
      { icon: 'seo', title: 'dsb.menu.seo', slug: DSB_ROUTE.SEO },
      { icon: 'threads', title: 'dsb.menu.threads', slug: DSB_ROUTE.THREADS },
    ],
  },
  CUSTOMIZE: {
    title: 'dsb.workspace.customize',
    icon: DSB_MENU_ICON.BASIC,
    overviewSlug: 'appearance/theme',
    initFold: false,
    children: [
      { icon: 'appearance', title: 'dsb.menu.appearance', slug: 'appearance/theme' },
      {
        icon: 'appearance',
        title: 'dsb.appearance.layout',
        slug: DSB_ROUTE.APPEARANCE,
        exact: true,
      },
      { icon: 'header', title: 'dsb.menu.header', slug: DSB_ROUTE.CLASSIC },
      { icon: 'footer', title: 'dsb.menu.footer', slug: DSB_ROUTE.FOOTER },
      { icon: 'alias', title: 'dsb.menu.alias', slug: DSB_ROUTE.ALIAS },
    ],
  },
  TEAM: {
    title: 'dsb.settings.team',
    icon: DSB_MENU_ICON.BASIC,
    overviewSlug: DSB_ROUTE.ADMINS,
    initFold: false,
    children: [{ icon: 'admins', title: 'dsb.menu.admins', slug: DSB_ROUTE.ADMINS }],
  },
  MODERATION: {
    title: 'dsb.settings.moderation',
    icon: DSB_MENU_ICON.CMS,
    overviewSlug: 'review-bot',
    initFold: false,
    children: [{ icon: 'content', title: 'dsb.settings.review_bot', slug: 'review-bot' }],
  },
  INTEGRATE: {
    title: 'dsb.menu.integrations',
    icon: DSB_MENU_ICON.BIND,
    overviewSlug: DSB_COVERS.INTEGRATIONS,
    initFold: false,
    children: [
      { icon: 'domain', title: 'dsb.menu.domain', slug: DSB_ROUTE.DOMAIN },
      { icon: 'thirdParty', title: 'dsb.menu.third_part', slug: DSB_ROUTE['THIRD-PART'] },
      { icon: 'widgets', title: 'dsb.menu.widgets', slug: DSB_ROUTE.WIDGETS },
      { icon: 'rss', title: 'dsb.workspace.rss', slug: DSB_ROUTE.RSS },
    ],
  },
}

export const WORKSPACE_TABS = ['home', 'cms', 'insights', 'settings'] as const
export type WorkspaceTab = (typeof WORKSPACE_TABS)[number]

export const WORKSPACE_LAYOUT_PATHS = [
  'appearance',
  'post/layout',
  'kanban/layout',
  'changelog/layout',
  'doc/layout/cover',
] as const

export enum MENU_VIEW {
  MAIN = 'main',
  SETTINGS = 'settings',
  DOC = 'doc',
  POST = 'post',
  KANBAN = 'kanban',
  CHANGELOG = 'changelog',
}

export const ALIAS_GROUP = {
  THREAD: DSB_ALIAS_ROUTE.THREAD,
  KANBAN: DSB_ALIAS_ROUTE.KANBAN,
  OTHERS: DSB_ALIAS_ROUTE.OTHERS,
}

export const BUILD_IN_ALIAS_SUGGESTIONS = {
  post: ['帖子', '讨论区', '论坛'],
  kanban: ['路线图', '规划', '蓝图'],
  changelog: ['新功能', '发布日志', '里程碑', '开发计划'],
  upvote: ['支持', '顶', '赞', '有帮助'],
  doc: ['文档', '帮助中心'],
  upvote_bug: ['同样问题', '复现', '求解决'],
  backlog: ['Backlog', '需求池', '待排期'],
  todo: ['Todo', '已排期', '评估中', '计划中'],
  wip: ['Wip', '完善中'],
  done: ['Done', '已解决'],
  rejected: ['Rejected', '已拒绝', '已关闭'],
  // category
  idea: ['想法', '功能建议', '功能需求', '新功能'],
  qa: ['问答', '求助 / 疑问', '使用帮助'],
  bug: ['问题上报', '缺陷', 'issue', 'bug'],
  discussion: ['讨论', '其他讨论', '其他话题'],
}

export const TW_CARD_OPTIONS = [
  {
    label: TW_CARD.SUMMARY,
    value: TW_CARD.SUMMARY,
  },

  {
    label: TW_CARD.SUMMARY_LARGE_IMAGE,
    value: TW_CARD.SUMMARY_LARGE_IMAGE,
  },
]

export const EMPTY_LINK_ITEM = {
  title: '',
  link: '',
  index: 0,
  group: ONE_LINK_GROUP,
  groupIndex: 0,
}

export const EMPTY_MEDIA_REPORT = {
  index: 0,
  title: '',
  favicon: '',
  siteName: '',
  url: '',
  editUrl: '',
}

export const BASEINFO_BASIC_KEYS: (keyof TDsbFieldMap)[] = [
  'locale',
  'title',
  'desc',
  'introduction',
  'homepage',
  'slug',
]
export const BASEINFO_LOGOS_KEYS: (keyof TDsbFieldMap)[] = ['logo', 'favicon']
export const BASEINFO_OTHER_KEYS: (keyof TDsbFieldMap)[] = [FIELD.CITY, FIELD.TECHSTACK]
export const COMMUNITY_BASEINFO_KEYS = [
  'title',
  'locale',
  'desc',
  'logo',
  'favicon',
  'slug',
  'homepage',
] as const

export const BASEINFO_KEYS: (keyof TDsbFieldMap)[] = [
  ...BASEINFO_BASIC_KEYS,
  ...BASEINFO_LOGOS_KEYS,
  ...BASEINFO_OTHER_KEYS,
]
