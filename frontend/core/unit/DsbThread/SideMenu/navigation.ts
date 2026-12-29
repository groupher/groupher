import { dsbRoutes, parseDsbPathname, resolveDsbRoute } from '~/platform'

import {
  CMS_MENU,
  HOME_MENU,
  INSIGHTS_MENU,
  MENU_VIEW,
  SETTINGS_MENU,
  WORKSPACE_LAYOUT_PATHS,
  type WorkspaceTab,
} from '../constant'
import { THREAD_MENU_CONFIG, THREAD_MENU_ROUTE_VIEW } from './ThreadMenu/registry'

const matches = (path: string, segment: string): boolean =>
  path === segment || path.startsWith(`${segment}/`)

/** 根据当前已确认路由的叶子计算菜单归属。 */
export function menuViewForPath(pathname: string): MENU_VIEW {
  const segments = parseDsbPathname(pathname)?.segments ?? []
  const path = segments.join('/')
  if (path === 'settings' || path === 'integrations') return MENU_VIEW.SETTINGS
  const settings = Object.values(SETTINGS_MENU).some((group) =>
    group.children.some((item) => matches(path, item.slug)),
  )
  if (
    settings ||
    WORKSPACE_LAYOUT_PATHS.some((target) => matches(path, target)) ||
    matches(path, 'doc/layout')
  )
    return MENU_VIEW.SETTINGS
  return (
    THREAD_MENU_ROUTE_VIEW[segments[0] as keyof typeof THREAD_MENU_ROUTE_VIEW] ?? MENU_VIEW.MAIN
  )
}

/** 根据已确认 URL 决定四个一级 Tab，栏目工作菜单属于 CMS。 */
export function workspaceTabForPath(pathname: string): WorkspaceTab {
  const path = parseDsbPathname(pathname)?.segments.join('/') ?? ''
  const view = menuViewForPath(pathname)
  if (view === MENU_VIEW.SETTINGS) return 'settings'
  if (
    view !== MENU_VIEW.MAIN ||
    matches(path, 'cms') ||
    matches(path, 'import-export') ||
    Object.values(CMS_MENU).some((group) => group.children.some((item) => matches(path, item.slug)))
  )
    return 'cms'
  if (
    matches(path, 'activity') ||
    Object.values(INSIGHTS_MENU).some(
      (group) =>
        group.children.some((item) => matches(path, item.slug)) ||
        matches(path, group.overviewSlug),
    )
  )
    return 'insights'
  return 'home'
}

export const WORKSPACE_TAB_DEFAULTS: Record<WorkspaceTab, readonly string[]> = {
  home: ['overview', ...HOME_MENU.ALERT.children.map(({ slug }) => slug)],
  cms: [
    'cms',
    ...Object.values(CMS_MENU).flatMap((group) => group.children.map(({ slug }) => slug)),
  ],
  insights: [
    'analysis',
    'trend',
    'monitoring',
    'monitoring/logs',
    'monitoring/mcp',
    'monitoring/api',
    'activity',
  ],
  settings: ['settings'],
}

/** 选择当前身份在指定 Tab 内的首个有效入口。 */
export function defaultTabPath(
  tab: WorkspaceTab,
  canAccess: (section: string) => boolean,
): string | undefined {
  return WORKSPACE_TAB_DEFAULTS[tab].map((path) => resolveMenuTarget(path, canAccess)).find(Boolean)
}

/** 校验记忆的地址仍属于目标 Tab 和当前授权范围。 */
export function isWorkspaceTabHref(
  tab: WorkspaceTab,
  href: string | undefined,
  community: string,
  canAccess: (section: string) => boolean,
): boolean {
  if (!href?.startsWith('/') || href.startsWith('//') || href.includes('\\')) return false
  const pathname = href.split(/[?#]/)[0]
  const meta = parseDsbPathname(pathname)
  const section = meta?.segments.join('/') ?? ''
  return (
    meta?.community === community &&
    section !== 'communities' &&
    workspaceTabForPath(pathname) === tab &&
    canAccess(section)
  )
}

/** 恢复已确认的同社区 Tab 地址，失效时选择授权默认入口。 */
export function resolveTabHref(
  tab: WorkspaceTab,
  href: string | undefined,
  community: string,
  search: string,
  canAccess: (section: string) => boolean,
): string | undefined {
  if (isWorkspaceTabHref(tab, href, community, canAccess)) return href
  const fallback = defaultTabPath(tab, canAccess)
  return fallback ? workspaceFallbackHref(community, fallback, search) : undefined
}

/** 校验返回地址属于当前社区且不会形成菜单返回循环。 */
export function validReturnPath(
  href: string | null,
  community: string,
  currentView: MENU_VIEW,
): boolean {
  if (!href?.startsWith('/') || href.startsWith('//') || href.includes('\\')) return false
  const pathname = href.split(/[?#]/)[0]
  const meta = parseDsbPathname(pathname)
  return meta?.community === community && menuViewForPath(pathname) !== currentView
}

/** 按路径段匹配菜单选中项，保留 Doc 布局的共同配置入口。 */
export function activeMenuItem(path: string, slug: string, exact = false): boolean {
  const segments = parseDsbPathname(path)?.segments.join('/') ?? ''
  if (
    slug === 'appearance' &&
    exact &&
    (WORKSPACE_LAYOUT_PATHS.some((target) => matches(segments, target)) ||
      matches(segments, 'doc/layout'))
  )
    return !matches(segments, 'appearance/theme') && !matches(segments, 'appearance/wallpaper')
  if (slug === 'appearance/theme' && matches(segments, 'appearance/wallpaper')) return true
  if (slug === 'doc/layout/cover' && matches(segments, 'doc/layout')) return true
  return slug === 'overview'
    ? !segments || segments === 'overview'
    : exact
      ? segments === slug
      : matches(segments, slug)
}

type Navigation = { href: string; view: MENU_VIEW }
export type ReturnPaths = Partial<Record<MENU_VIEW, string>>

/** 栏目来源只随 CMS 内部导航变化，切换一级 Tab 不消费来源。 */
export function updateReturnPaths(
  paths: ReturnPaths,
  previous: Navigation,
  next: Navigation,
): ReturnPaths {
  if (workspaceTabForPath(next.href.split(/[?#]/)[0]) !== 'cms') return paths
  if (workspaceTabForPath(previous.href.split(/[?#]/)[0]) !== 'cms') return paths
  if (previous.view === next.view) return paths
  if (paths[previous.view] === next.href) return {}
  return next.view === MENU_VIEW.MAIN ? {} : { [next.view]: previous.href }
}

/** 获取栏目已有的配置入口，未实现的栏目配置不显示。 */
export function settingsTargetForView(view: MENU_VIEW): string | null {
  const path = view === MENU_VIEW.DOC ? 'doc/layout/cover' : `${view}/layout`
  return WORKSPACE_LAYOUT_PATHS.some((item) => item === path) ? path : null
}

/** A thread root opens the first admitted business leaf, preferring its normal entry. */
export function resolveMenuTarget(
  path: string,
  canAccess: (section: string) => boolean,
): string | undefined {
  if (path === 'appearance') return WORKSPACE_LAYOUT_PATHS.find(canAccess)
  if (path === 'appearance/theme')
    return ['appearance/theme', 'appearance/wallpaper'].find(canAccess)
  const view = THREAD_MENU_ROUTE_VIEW[path as keyof typeof THREAD_MENU_ROUTE_VIEW]
  const config = view ? THREAD_MENU_CONFIG[view] : null
  const candidates = config
    ? [config.entryPath, ...config.items.map((item) => `${config.baseRoute}/${item.path}`)]
    : [path]
  return candidates.find(canAccess)
}

/** A return target is selected only when its view and authorization remain valid. */
export function resolveReturnPath(
  candidates: readonly (string | null)[],
  community: string,
  currentView: MENU_VIEW,
  canAccess: (section: string) => boolean,
): string | undefined {
  return candidates.find((href): href is string => {
    if (!href || !validReturnPath(href, community, currentView)) return false
    const path = href.split(/[?#]/)[0]
    const section = parseDsbPathname(path)?.segments.join('/') ?? ''
    return canAccess(section)
  })
}

/** 社区切换直接进入目标社区根路径，由服务端选择授权入口。 */
export function workspaceCommunityRootHref(community: string, searchStr: string): string {
  const current = new URLSearchParams(searchStr)
  const search = new URLSearchParams()
  const lang = current.get('lang')
  if (lang) search.set('lang', lang)
  return `/${encodeURIComponent(community)}${search.size ? `?${search}` : ''}`
}

/** 默认返回只继承社区 Shell 支持的语言和演示模式。 */
export function workspaceFallbackHref(
  community: string,
  section: string,
  searchStr: string,
): string {
  const search = new URLSearchParams(searchStr)
  return resolveDsbRoute(
    dsbRoutes.section({
      community,
      section,
      search: { lang: search.get('lang'), mode: search.get('mode') },
    }),
    {},
  )
}
