import { afterEach, describe, expect, it, vi } from 'vitest'

import {
  getDashUrl,
  isApplyHost,
  isApplyRoute,
  isAuthRoute,
  isDashHost,
  isDashRoute,
  isGraphqlRoute,
  isLandingHost,
  isLandingStaticRoute,
  isPlatformRootHost,
  isPressRoute,
  resolveGatewayTarget,
  SITE,
} from './routing'

describe('dev-gateway/routing', () => {
  afterEach(() => vi.unstubAllEnvs())
  const resolve = (
    pathname: string,
    host: string,
    search = '',
    forwardedHost?: string,
    method = 'GET',
    referer?: string,
  ) =>
    resolveGatewayTarget({
      pathname,
      search,
      host,
      forwardedHost,
      method,
      referer,
    })

  it('keeps MCP endpoints off the public site gateway', () => {
    for (const path of ['/mcp', '/oauth/token', '/.well-known/oauth-authorization-server']) {
      expect(resolve(path, 'groupher.localhost').targetType).toBe('not-found')
    }
  })

  it('recognizes only surviving product subdomains', () => {
    expect(isLandingHost('landing.groupher.localhost')).toBe(true)
    expect(isDashHost('dash.groupher.localhost')).toBe(true)
    expect(isApplyHost('apply.groupher.localhost')).toBe(true)
    expect(isLandingHost('retired.groupher.localhost')).toBe(false)
    expect(isDashHost('community.groupher.localhost')).toBe(false)
  })

  it('keeps public route predicates at the dev boundary', () => {
    expect(isAuthRoute('/api/auth/callback/github')).toBe(true)
    expect(isGraphqlRoute('/graphql')).toBe(true)
    expect(isGraphqlRoute('/api/graphql')).toBe(true)
    expect(isPressRoute('/home/post/1.md')).toBe(true)
    expect(isPlatformRootHost('groupher.localhost')).toBe(true)
    expect(isPlatformRootHost('docs.example.com')).toBe(false)
  })

  it('recognizes only the configured sibling root in managed development', () => {
    vi.stubEnv('NODE_ENV', 'development')
    vi.stubEnv('DEV_HUB_MANAGED_ENVIRONMENT', 'true')
    vi.stubEnv('DEV_HUB_PUBLIC_ROOT', 'groupher-feature.localhost')
    expect(isPlatformRootHost('groupher-feature.localhost')).toBe(true)
    expect(resolve('/home', 'groupher-feature.localhost').targetType).toBe('community')
    expect(
      resolve('/graphql', 'groupher-feature.localhost', '', undefined, 'POST').targetType,
    ).toBe('phoenix')
    expect(isPlatformRootHost('groupher-other.localhost')).toBe(false)
    expect(isPlatformRootHost('groupher.localhost')).toBe(false)
    expect(isDashHost('dash.groupher.localhost')).toBe(false)
    vi.stubEnv('NODE_ENV', 'production')
    expect(isPlatformRootHost('groupher-feature.localhost')).toBe(false)
  })

  it('keeps only Landing static assets as a named static product route', () => {
    expect(isLandingStaticRoute('/landing/assets/app.js')).toBe(true)
    expect(isLandingStaticRoute('/dashboard/assets/app.js')).toBe(false)
  })

  it('preserves Dash paths and search on its dedicated host', () => {
    expect(isDashRoute('/home/overview', 'dash.groupher.com')).toBe(true)
    expect(isApplyRoute('/review/app_1', 'apply.groupher.com')).toBe(true)

    const url = getDashUrl('/home/overview', 'dash.groupher.com', '?tab=a')
    expect(url.origin).toBe(new URL(SITE.DASH).origin)
    expect(url.pathname).toBe('/home/overview')
    expect(url.search).toBe('?tab=a')
  })

  it('routes public Landing, Community, Auth and GraphQL requests through the shared contract', () => {
    expect(resolve('/', 'groupher.localhost').targetType).toBe('landing')
    expect(resolve('/pricing', 'groupher.localhost').targetType).toBe('landing')
    expect(resolve('/oss', 'groupher.localhost').targetType).toBe('landing')
    expect(resolve('/home', 'groupher.localhost').targetType).toBe('community')
    expect(resolve('/api/auth/providers', 'groupher.localhost').targetType).toBe('auth')

    const graphql = resolve('/graphql', 'groupher.localhost', '', undefined, 'POST')
    expect(graphql.targetType).toBe('phoenix')
    expect(graphql.targetUrl.pathname).toBe('/graphql')
    expect(graphql.requestHeaderPolicy).toBe('graphql-browser-clean')

    const api = resolve('/api/graphql', 'groupher.localhost', '', undefined, 'POST')
    expect(api.targetType).toBe('phoenix')
    expect(api.targetUrl.pathname).toBe('/api/graphql')
    expect(api.requestHeaderPolicy).toBe('graphql-token')

    const widget = resolve('/api/widget/graphql', 'groupher.localhost', '?widgetId=example')
    expect(widget.targetType).toBe('phoenix')
    expect(widget.targetUrl.pathname + widget.targetUrl.search).toBe(
      '/api/widget/graphql?widgetId=example',
    )
    expect(widget.requestHeaderPolicy).toBe('widget-public')
  })

  it('routes surviving dedicated product hosts directly', () => {
    expect(resolve('/home/overview', 'dash.groupher.localhost').targetType).toBe('dash')
    expect(resolve('/review', 'apply.groupher.localhost').targetType).toBe('apply')
    expect(resolve('/pricing', 'landing.groupher.localhost').targetType).toBe('landing')
    expect(resolve('/graphql', 'landing.groupher.localhost').requestHeaderPolicy).toBe(
      'graphql-browser-clean',
    )
    expect(resolve('/oss', 'landing.groupher.localhost').targetType).toBe('landing')
    expect(resolve('/home', 'community.groupher.localhost').targetType).toBe('community')
  })

  it('keeps nested Landing Vite modules on Landing without a referring page', () => {
    vi.stubEnv('NODE_ENV', 'development')
    const pathname = '/__landing_dev/@id/virtual:tanstack-start-dev-client-entry'
    const asset = resolve(pathname, 'groupher.localhost', '?v=123')
    expect(asset.targetType).toBe('landing')
    expect(asset.targetUrl.pathname + asset.targetUrl.search).toBe(pathname + '?v=123')
  })

  it('routes TanStack development assets and server functions using the originating host', () => {
    expect(
      resolve(
        '/@id/virtual:tanstack-start-dev-client-entry',
        'groupher.localhost',
        '',
        undefined,
        'GET',
        'https://dash.groupher.localhost/home/overview',
      ).targetType,
    ).toBe('dash')

    expect(
      resolve(
        '/_serverFn/loadCommunity',
        'groupher.localhost',
        '',
        undefined,
        'GET',
        'https://apply.groupher.localhost/review',
      ).targetType,
    ).toBe('apply')

    expect(
      resolve(
        '/icons/groupher.svg',
        'groupher.localhost',
        '',
        undefined,
        'GET',
        'https://landing.groupher.localhost/pricing',
      ).targetType,
    ).toBe('landing')
  })
})
