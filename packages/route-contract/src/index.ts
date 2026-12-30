import { WIDGET_GRAPHQL_ROUTE } from '@groupher/contracts/widget'

import { widgetSubmissionRoute } from '#widget'
import { isWidgetAssetPath } from '#widget'

export { isWidgetAssetPath, isWidgetPublicId, validateWidgetRequest } from '#widget'

export type RouteTargetType =
  | 'health'
  | 'landing'
  | 'community'
  | 'auth'
  | 'phoenix'
  | 'press'
  | 'mcp'
  | 'not-found'

export type RequestHeaderPolicy =
  | 'pass-through'
  | 'graphql-browser-clean'
  | 'widget-public'
  | 'public-output'
  | 'mcp'

export type PublicRoute = {
  routeClass: string
  targetType: RouteTargetType
  pathname: string
  requestHeaderPolicy: RequestHeaderPolicy
  communitySlug?: string
  allowedMethods?: readonly string[]
}

export type ResolvePublicRouteInput = {
  hostname: string
  pathname: string
  method?: string
  customDomainCommunities?: Readonly<Record<string, string>>
  platformHosts?: readonly string[]
  mcpHost?: string
}

export const PRODUCTION_PLATFORM_HOSTS = ['groupher.com', 'www.groupher.com'] as const
export const PLATFORM_ROOT_HOSTS = [
  ...PRODUCTION_PLATFORM_HOSTS,
  'groupher.localhost',
  'www.groupher.localhost',
  'localhost',
  '127.0.0.1',
] as const
export const PLATFORM_HOSTS = [...PLATFORM_ROOT_HOSTS, 'community.groupher.localhost'] as const

/** Identifies a Groupher-owned host rather than a custom community domain. */
export const isPlatformHost = (hostname: string): boolean => {
  const host = hostname.split(':')[0].toLowerCase().replace(/\.$/, '')
  return (
    (PLATFORM_HOSTS as readonly string[]).includes(host) ||
    /^(?:(?:community|www)\.)?groupher-[a-z0-9]+(?:-[a-z0-9]+)*\.localhost$/.test(host)
  )
}

/** Public API paths shared by frontend transports and platform routing. */
export const BROWSER_GRAPHQL_ROUTE = '/graphql'

const AUTH_API_ROOT = '/api/auth'

export const API_ROUTE = {
  AUTH: AUTH_API_ROOT,
  ARTIMENT_IMPORT: '/api/artiment/import',
  DOCS_IMPORT_ARCHIVES: '/api/docs/import/archives',
  DOCS_ASSETS: '/api/docs/assets',
  DOCS_EXPORT_PREPARE: '/api/docs/export/prepare',
  DOCS_EXPORT_DOWNLOAD: '/api/docs/export/download',
  CONTENT_PUBLISH: '/api/content/publish',
  SLUGIFY: '/api/utils/slugify',
} as const

/** Auth service routes shared by the service and browser clients. */
export const AUTH_ROUTE = {
  ROOT: AUTH_API_ROOT,
  WILDCARD: `${AUTH_API_ROOT}/*`,
  SESSION: `${AUTH_API_ROOT}/session`,
  TOKEN_REFRESH: `${AUTH_API_ROOT}/token/refresh`,
  SESSIONS: `${AUTH_API_ROOT}/sessions`,
  SESSION_REVOKE_OTHERS: `${AUTH_API_ROOT}/sessions/revoke-others`,
  LOGOUT: `${AUTH_API_ROOT}/logout`,
  TEST_LOGIN: `${AUTH_API_ROOT}/test-login`,
  ACCOUNTS: `${AUTH_API_ROOT}/accounts`,
  ACCOUNT_LINK: `${AUTH_API_ROOT}/accounts/:provider/link`,
  ACCOUNT_CALLBACK: `${AUTH_API_ROOT}/accounts/:provider/callback`,
  ACCOUNT_UNLINK: `${AUTH_API_ROOT}/accounts/:publicRef/unlink`,
  SESSION_REVOKE: `${AUTH_API_ROOT}/sessions/:publicRef/revoke`,
  accountCallback: (provider: string) => `${AUTH_API_ROOT}/accounts/${provider}/callback`,
} as const

export const COMMUNITY_SLUG_RE = /^[a-z][a-z0-9]*(?:-[a-z0-9]+)*$/

const LANDING_PATHS = new Set(['/', '/pricing', '/oss', '/book-demo', '/brand'])
const LANDING_STATIC_ASSET_PREFIXES = [
  '/landing/assets/',
  '/landing/apply/',
  '/landing/intro/',
  '/landing/products/',
  '/landing/seo/',
  '/landing/stacks/',
  '/landing/wallpaper/',
  '/avatars/',
  '/icons/',
  '/locales/',
  '/pattern/',
  '/pwa/',
]
const LANDING_ROOT_STATIC_ASSET_RE =
  /^\/(?:landing\/)?[^/]+\.(?:avif|gif|ico|jpe?g|json|png|svg|txt|webp|xml)$/
const DASHBOARD_API_PREFIXES = ['/api/content/', '/api/docs/import/', '/api/internal/docs-import/']
const DELETED_DASHBOARD_API_PATHS = new Set(['/api/revalidate/community'])

const normalizeHostname = (hostname: string): string =>
  hostname.trim().toLowerCase().replace(/\.$/, '').split(':')[0]

const normalizeExplicitPath = (pathname: string): string => {
  const normalized = pathname.replace(/\/+$/, '')
  return normalized || '/'
}

/** Checks the byte-limited slug grammar shared by platform and custom hosts. */
export const isValidCommunitySlug = (value: string): boolean =>
  new TextEncoder().encode(value).byteLength <= 30 && COMMUNITY_SLUG_RE.test(value)

/** Identifies landing pages that must stay on the platform root. */
export const isLandingPath = (pathname: string): boolean =>
  LANDING_PATHS.has(normalizeExplicitPath(pathname))

/** Identifies landing static assets before a path can be interpreted as a slug. */
export const isLandingStaticAssetPath = (pathname: string): boolean =>
  isWidgetAssetPath(pathname) ||
  LANDING_STATIC_ASSET_PREFIXES.some((prefix) => pathname.startsWith(prefix)) ||
  LANDING_ROOT_STATIC_ASSET_RE.test(pathname)

/** Identifies the Auth service's public API path family. */
export const isAuthRoute = (pathname: string): boolean =>
  pathname === AUTH_API_ROOT || pathname.startsWith(`${AUTH_API_ROOT}/`)

/** Identifies GraphQL execution and public Widget paths handled by Phoenix. */
export const isGraphqlRoute = (pathname: string): boolean =>
  pathname === BROWSER_GRAPHQL_ROUTE || pathname === WIDGET_GRAPHQL_ROUTE

/** Identifies public Press output paths for platform-host routing. */
export const isPressRoute = (pathname: string): boolean =>
  /^\/[^/]+\/(?:post|blog|changelog|doc)\/.+\.md$/.test(pathname) ||
  /^\/[^/]+\/feed\.(?:xml|atom|json)$/.test(pathname) ||
  /^\/[^/]+\/(?:post|blog|changelog|doc)\/feed\.xml$/.test(pathname) ||
  /^\/[^/]+\/(?:llms\.txt|sitemap\.xml)$/.test(pathname)

const isCustomDomainPressRoute = (pathname: string): boolean =>
  /^\/(?:post|blog|changelog|doc)\/.+\.md$/.test(pathname) ||
  /^\/feed\.(?:xml|atom|json)$/.test(pathname) ||
  /^\/(?:post|blog|changelog|doc)\/feed\.xml$/.test(pathname) ||
  /^\/(?:llms\.txt|sitemap\.xml)$/.test(pathname)

const isDeletedProductRoute = (pathname: string): boolean => {
  const parts = pathname.split('/').filter(Boolean)
  return (
    pathname === '/apply' ||
    pathname.startsWith('/apply/') ||
    (parts.length >= 2 && (parts[1] === 'dashboard' || parts[1] === 'dash'))
  )
}

const isRetiredApiRoute = (pathname: string): boolean =>
  DELETED_DASHBOARD_API_PATHS.has(pathname) ||
  DASHBOARD_API_PREFIXES.some((prefix) => pathname.startsWith(prefix))

const landingTargetPath = (pathname: string): string =>
  pathname.startsWith('/landing/assets/') ? pathname.slice('/landing'.length) : pathname

const route = (
  targetType: RouteTargetType,
  pathname: string,
  requestHeaderPolicy: RequestHeaderPolicy = 'pass-through',
  communitySlug?: string,
  routeClass: string = targetType,
): PublicRoute => ({
  routeClass,
  targetType,
  pathname,
  requestHeaderPolicy,
  ...(communitySlug ? { communitySlug } : {}),
})

/** Docs 原图只通过精确的资源引用读取。 */
export const isDocAsset = (pathname: string): boolean =>
  pathname.startsWith(API_ROUTE.DOCS_ASSETS + '/') &&
  /^asset_[a-zA-Z0-9_-]{1,74}$/.test(pathname.slice(API_ROUTE.DOCS_ASSETS.length + 1))

/** 判断路径是否属于按发言权限交付的附件。 */
export const isSubmissionAsset = (pathname: string) =>
  /^\/api\/annotation-images\/[1-9]\d*\/[0-9a-f-]{36}\/[1-9]\d*\/(original|thumbnail)$/.test(
    pathname,
  ) ||
  /^\/api\/submission-attachments\/[1-9]\d*\/[0-9a-f-]{36}\/(post|comment)\/[1-9]\d*$/.test(
    pathname,
  )

const resolvePlatformRoute = (pathname: string, method: string): PublicRoute => {
  if (pathname === '/health' && method === 'GET') return route('health', pathname)
  if (pathname === '/health') {
    return route('not-found', pathname, 'pass-through', undefined, 'health-method')
  }
  if (pathname.startsWith('/health/')) {
    return route('not-found', pathname, 'pass-through', undefined, 'reserved-health')
  }
  if (isPressRoute(pathname)) return route('press', pathname, 'public-output')
  if (isLandingPath(pathname) || isLandingStaticAssetPath(pathname)) {
    return route(
      'landing',
      landingTargetPath(pathname),
      'pass-through',
      undefined,
      isLandingPath(pathname) ? 'landing-page' : 'landing-asset',
    )
  }
  if (isAuthRoute(pathname)) return route('auth', pathname)
  if (widgetSubmissionRoute(pathname)) return route('phoenix', pathname, 'widget-public')
  if (/^\/api\/widgets\/w_[A-Za-z0-9_-]{22}\/(?:session|locator)\/account$/.test(pathname)) {
    return method === 'POST'
      ? route('phoenix', pathname, 'graphql-browser-clean')
      : route('not-found', pathname)
  }
  if (pathname === BROWSER_GRAPHQL_ROUTE || isSubmissionAsset(pathname)) {
    return route('phoenix', pathname, 'graphql-browser-clean')
  }
  if (pathname === WIDGET_GRAPHQL_ROUTE) {
    return route('phoenix', pathname, 'widget-public')
  }
  if (isDocAsset(pathname)) {
    return method === 'GET' ? route('community', pathname) : route('not-found', pathname)
  }
  if (pathname === API_ROUTE.SLUGIFY) {
    return route('community', pathname, 'pass-through', undefined, 'community-tool')
  }
  if (pathname === API_ROUTE.CONTENT_PUBLISH) {
    return route('community', pathname, 'pass-through', undefined, 'community-publisher')
  }
  if (isDeletedProductRoute(pathname) || isRetiredApiRoute(pathname)) {
    return route('not-found', pathname, 'pass-through', undefined, 'removed-product')
  }
  if (pathname === '/api' || pathname.startsWith('/api/')) {
    return route('not-found', pathname, 'pass-through', undefined, 'unknown-api')
  }

  const slug = pathname.split('/').filter(Boolean)[0]
  if (slug && isValidCommunitySlug(slug)) return route('community', pathname, 'pass-through', slug)

  return route('not-found', pathname, 'pass-through', undefined, 'invalid-public-path')
}

const resolveCustomDomainRoute = (
  pathname: string,
  communitySlug: string,
  method: string,
): PublicRoute => {
  if (isDocAsset(pathname)) {
    return method === 'GET'
      ? route('community', pathname, 'pass-through', communitySlug)
      : route('not-found', pathname)
  }
  if (widgetSubmissionRoute(pathname))
    return route('phoenix', pathname, 'widget-public', communitySlug)
  if (pathname === BROWSER_GRAPHQL_ROUTE || isSubmissionAsset(pathname)) {
    return route('phoenix', pathname, 'graphql-browser-clean', communitySlug)
  }
  if (pathname === API_ROUTE.CONTENT_PUBLISH) {
    return route('community', pathname, 'pass-through', communitySlug, 'custom-community-publisher')
  }
  if (pathname === API_ROUTE.SLUGIFY) {
    return route('community', pathname, 'pass-through', communitySlug, 'custom-community-tool')
  }
  const internalPath = `/${communitySlug}${pathname === '/' ? '' : pathname}`
  if (isCustomDomainPressRoute(pathname)) {
    return route('press', internalPath, 'public-output', communitySlug)
  }
  return route('community', internalPath, 'pass-through', communitySlug)
}

const MCP_METHODS = new Map<string, readonly string[]>([
  ['/.well-known/oauth-protected-resource', ['GET']],
  ['/.well-known/oauth-authorization-server', ['GET']],
  ['/authorize', ['GET', 'POST']],
  ['/authorize/resume', ['GET']],
  ['/oauth/token', ['POST']],
  ['/', ['GET', 'POST', 'DELETE', 'OPTIONS']],
])

const isReservedMcpPath = (path: string): boolean => {
  const normalized = normalizeExplicitPath(path)
  return (
    (normalized !== '/' && MCP_METHODS.has(normalized)) ||
    normalized === '/mcp' ||
    path.startsWith('/mcp/')
  )
}

/** Resolves the production public host/path contract without runtime dependencies. */
export const resolvePublicRoute = ({
  hostname,
  pathname,
  method = 'GET',
  customDomainCommunities = {},
  platformHosts = PRODUCTION_PLATFORM_HOSTS,
  mcpHost,
}: ResolvePublicRouteInput): PublicRoute => {
  const normalizedHost = normalizeHostname(hostname)
  if (mcpHost && normalizedHost === normalizeHostname(mcpHost)) {
    const allowedMethods = MCP_METHODS.get(pathname)
    if (!allowedMethods) return route('not-found', pathname, 'mcp')
    if (allowedMethods.includes(method.toUpperCase())) return route('mcp', pathname, 'mcp')
    return { ...route('not-found', pathname, 'mcp', undefined, 'mcp-method'), allowedMethods }
  }
  if (isReservedMcpPath(pathname)) return route('not-found', pathname)
  const normalizedPlatformHosts = platformHosts.map(normalizeHostname)
  if (normalizedPlatformHosts.includes(normalizedHost)) {
    return resolvePlatformRoute(pathname, method.toUpperCase())
  }

  const communitySlug = customDomainCommunities[normalizedHost]
  if (!communitySlug || !isValidCommunitySlug(communitySlug)) {
    return route('not-found', pathname, 'pass-through', undefined, 'unknown-host')
  }
  return resolveCustomDomainRoute(pathname, communitySlug, method.toUpperCase())
}
