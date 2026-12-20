import { dsbRoutes, parseDsbPathname, resolveDsbRoute } from '~/platform'

import { MENU_VIEW, SETTINGS_MENU } from '../constant'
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
  if (settings || matches(path, 'doc/layout')) return MENU_VIEW.SETTINGS
  return (
    THREAD_MENU_ROUTE_VIEW[segments[0] as keyof typeof THREAD_MENU_ROUTE_VIEW] ?? MENU_VIEW.MAIN
  )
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
  if (slug === 'doc/layout/cover' && matches(segments, 'doc/layout')) return true
  return slug === 'overview' ? !segments : exact ? segments === slug : matches(segments, slug)
}

type Navigation = { href: string; view: MENU_VIEW }
export type ReturnPaths = Partial<Record<MENU_VIEW, string>>

/** 在已确认路由切换后更新栏目来源与独立的 Settings 来源。 */
export function updateReturnPaths(
  paths: ReturnPaths,
  previous: Navigation,
  next: Navigation,
): ReturnPaths {
  if (previous.view === next.view) return paths
  if (next.view === MENU_VIEW.SETTINGS) return { ...paths, [MENU_VIEW.SETTINGS]: previous.href }
  if (previous.view === MENU_VIEW.SETTINGS) {
    const source = paths[MENU_VIEW.SETTINGS]
    const { [MENU_VIEW.SETTINGS]: _, ...remaining } = paths
    if (source && menuViewForPath(source.split(/[?#]/)[0]) === next.view) return remaining
    return {}
  }
  return next.view === MENU_VIEW.MAIN ? {} : { [next.view]: previous.href }
}

/** 获取栏目已有的配置入口，未实现的栏目配置不显示。 */
export function settingsTargetForView(view: MENU_VIEW): string | null {
  const path = view === MENU_VIEW.DOC ? 'doc/layout/cover' : `${view}/layout`
  return SETTINGS_MENU.CHANNELS.children.some((item) => item.slug === path) ? path : null
}

/** A thread root opens the first admitted business leaf, preferring its normal entry. */
export function resolveMenuTarget(
  path: string,
  canAccess: (section: string) => boolean,
): string | undefined {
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
