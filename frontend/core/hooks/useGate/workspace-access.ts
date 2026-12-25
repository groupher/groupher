import { GATE_ACTION as A, type TGateAction } from '@groupher/contracts/gate'

import type { TGateContext } from './facts'

type WorkspaceGate = {
  can: (action: TGateAction, context?: TGateContext) => boolean
  isRoot: boolean
  isLord: boolean
}

type Rule = readonly TGateAction[] | 'owner'

const SETTINGS_RULES: Record<string, Rule> = {
  'appearance/theme': [A.DASHBOARD_THEME_UPDATE],
  'post/layout': 'owner',
  'doc/layout': 'owner',
  'kanban/layout': 'owner',
  'changelog/layout': 'owner',
  info: 'owner',
  browsing: 'owner',
  seo: 'owner',
  alias: 'owner',
  appearance: 'owner',
  header: 'owner',
  footer: 'owner',
  threads: [A.THREAD_CREATE, A.THREAD_SET, A.THREAD_UNSET],
  rss: [A.DASHBOARD_RSS_UPDATE],
  admins: [A.ADMIN_INVITE, A.ADMIN_PERMISSIONS_UPDATE, A.ADMIN_REMOVE, A.ADMIN_REQUEST_DECIDE],
  'review-bot': [A.REVIEW_CONFIGURE],
  domain: 'owner',
  'third-part': 'owner',
  widgets: 'owner',
}

const CMS_RULES: Record<string, Rule> = {
  'doc/faq': 'owner',
  'post/trash': [A.COMMUNITY_ARTICLE_TRASH_READ],
  'changelog/trash': [A.COMMUNITY_ARTICLE_TRASH_READ],
  'doc/import': [A.DOC_IMPORT],
  'doc/cover': [A.DOC_QUEUE_WRITE, A.DOC_QUEUE_PREVIEW, A.DOC_QUEUE_APPROVE, A.DOC_QUEUE_PUBLISH],
  'doc/editor': [A.DOC_QUEUE_WRITE, A.DOC_QUEUE_APPROVE, A.DOC_QUEUE_PUBLISH],
  post: [
    A.POST_PIN,
    A.POST_UNDO_PIN,
    A.POST_SINK,
    A.POST_UNDO_SINK,
    A.POST_LOCK_COMMENT,
    A.POST_UNDO_LOCK_COMMENT,
    A.POST_SET_CATEGORY,
    A.ARTICLE_INSIGHTS_READ,
  ],
  changelog: [
    A.CHANGELOG_PIN,
    A.CHANGELOG_UNDO_PIN,
    A.CHANGELOG_SINK,
    A.CHANGELOG_UNDO_SINK,
    A.CHANGELOG_LOCK_COMMENT,
    A.CHANGELOG_UNDO_LOCK_COMMENT,
    A.ARTICLE_INSIGHTS_READ,
  ],
  kanban: [A.TICKET_READ_INTERNAL],
  doc: [
    A.DOC_QUEUE_WRITE,
    A.DOC_QUEUE_PREVIEW,
    A.DOC_QUEUE_APPROVE,
    A.DOC_QUEUE_PUBLISH,
    A.DOC_IMPORT,
  ],
  tags: [
    A.COMMUNITY_TAG_CREATE,
    A.COMMUNITY_TAG_UPDATE,
    A.COMMUNITY_TAG_DELETE,
    A.COMMUNITY_TAG_REINDEX,
  ],
  assets: [A.ASSET_UPLOAD],
  broadcast: 'owner',
}

const MONITOR_RULES: Record<string, Rule> = {
  'monitoring/logs': [A.LOGGER_READ],
  'monitoring/mcp': [A.MCP_COMMUNITY_READ],
  'monitoring/api': [A.API_MONITOR_READ],
}

const ANALYTICS_RULES = {
  analysis: [A.ANALYSIS_WEB_READ],
  trend: [A.ANALYSIS_WEB_READ],
  activity: [A.AUDIT_READ],
} as const
const HOME_RULES: Record<string, Rule> = {
  review: [A.REVIEW_READ],
  'review-queue': [A.REVIEW_READ],
}
const RULES = {
  ...SETTINGS_RULES,
  ...CMS_RULES,
  ...HOME_RULES,
  ...MONITOR_RULES,
  ...ANALYTICS_RULES,
}

const match = (path: string, candidate: string) =>
  path === candidate || path.startsWith(candidate + '/')

/** Existing read-only public design demonstration uses these configuration pages. */
export function canAccessWorkspaceDemoPath(section: string): boolean {
  const paths = [
    'overview',
    'settings',
    'info',
    'info/logos',
    'info/other',
    'info/social',
    'appearance',
    'appearance/theme',
    'seo',
    'seo/twitter',
    'alias',
    'alias/kanban',
    'alias/others',
    'browsing',
    'header',
    'footer',
  ]
  return !section || paths.includes(section)
}

/** Checks Workspace section admission from the same Passport facts used by its menu and SSR. */
export function canAccessWorkspacePath(
  path: string,
  community: string,
  gate: WorkspaceGate,
): boolean {
  const normalized = path.replace(/^\/+|\/+$/g, '')
  const can = (rule: Rule) =>
    gate.isRoot ||
    gate.isLord ||
    (rule === 'owner'
      ? gate.can(A.COMMUNITY_UPDATE)
      : rule.some((action) => gate.can(action, { scope: 'community', community })))

  if (!normalized || normalized === 'overview')
    return (
      gate.isRoot || gate.isLord || gate.can(A.ANALYSIS_WEB_READ, { scope: 'community', community })
    )
  if (normalized === 'communities') return defaultWorkspacePath(community, gate) !== undefined
  if (normalized === 'favorites')
    return (
      canAccessWorkspacePath('overview', community, gate) || Object.values(HOME_RULES).some(can)
    )
  if (normalized === 'import-export') return Object.values(CMS_RULES).some(can)
  if (normalized === 'settings') return Object.values(SETTINGS_RULES).some(can)
  if (normalized === 'integrations') return can('owner')
  if (normalized === 'cms') return Object.values(CMS_RULES).some(can)
  if (normalized === 'monitoring') return Object.values(MONITOR_RULES).some(can)
  const key = Object.keys(RULES)
    .sort((left, right) => right.length - left.length)
    .find((candidate) => match(normalized, candidate))
  return key ? can(RULES[key as keyof typeof RULES]) : false
}

const THREAD_ENTRIES: Record<string, readonly string[]> = {
  post: ['post/content', 'post/trash'],
  changelog: ['changelog/content', 'changelog/trash'],
  doc: ['doc/editor', 'doc/cover', 'doc/faq', 'doc/import'],
  kanban: ['kanban/content'],
}

/** 根据具体栏目权限选择可访问的入口叶子页面。 */
export function accessibleWorkspaceThreadEntry(
  section: string,
  community: string,
  gate: WorkspaceGate,
): string | undefined {
  return THREAD_ENTRIES[section]?.find((path) => canAccessWorkspacePath(path, community, gate))
}

/** 返回当前身份可访问的第一个 Workspace 页面。 */
export function defaultWorkspacePath(community: string, gate: WorkspaceGate): string | undefined {
  const candidates = [
    'overview',
    'review',
    'review-queue',
    'post/content',
    'post/trash',
    'changelog/content',
    'changelog/trash',
    'doc/editor',
    'doc/cover',
    'doc/import',
    'kanban/content',
    'tags',
    'assets',
    'broadcast',
    'analysis',
    'trend',
    'monitoring',
    'activity',
    'settings',
  ]
  return candidates.find((path) => canAccessWorkspacePath(path, community, gate))
}
