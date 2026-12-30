import { describe, expect, it } from 'vitest'

import { isValidCommunitySlug, resolvePublicRoute } from './index'

const resolveRoot = (pathname: string) => resolvePublicRoute({ hostname: 'groupher.com', pathname })

describe('community slug contract', () => {
  it.each(['home', 'web-dev', 'a1', 'a-b2'])('accepts %s', (slug) => {
    expect(isValidCommunitySlug(slug)).toBe(true)
  })

  it.each(['Home', '1home', '-home', 'home-', 'home--dev', 'a'.repeat(31)])(
    'rejects %s',
    (slug) => {
      expect(isValidCommunitySlug(slug)).toBe(false)
    },
  )
})

describe('platform root routes', () => {
  it.each(['/', '/pricing', '/pricing/', '/oss', '/oss/', '/book-demo', '/brand', '/brand/'])(
    'routes Landing page %s',
    (pathname) => {
      expect(resolveRoot(pathname).targetType).toBe('landing')
    },
  )

  it.each([
    '/sitemap.xml',
    '/llms.txt',
    '/robots.txt',
    '/favicon.ico',
    '/widget/v1.js',
    '/widget/assets/widget-runtime.12345678.js',
    '/landing/assets/app.js',
    '/landing/wallpaper/amber-mauve-wide.webp',
    '/icons/logo.svg',
  ])('routes Landing asset %s', (pathname) => {
    expect(resolveRoot(pathname).targetType).toBe('landing')
  })

  it('maps the public Landing asset namespace to the static bundle path', () => {
    expect(resolveRoot('/landing/assets/app.js')).toMatchObject({
      targetType: 'landing',
      pathname: '/assets/app.js',
    })
  })

  it('routes exact Docs images to Community on both public hosts', () => {
    const pathname = '/api/docs/assets/asset_example'
    expect(resolveRoot(pathname)).toMatchObject({ targetType: 'community', pathname })
    expect(
      resolvePublicRoute({
        hostname: 'talk.example.com',
        customDomainCommunities: { 'talk.example.com': 'home' },
        pathname,
      }),
    ).toMatchObject({ targetType: 'community', pathname })
    expect(resolveRoot(pathname + '/extra').targetType).toBe('not-found')
    expect(
      resolvePublicRoute({ hostname: 'groupher.com', pathname, method: 'POST' }).targetType,
    ).toBe('not-found')
  })

  it.each(['original', 'thumbnail'])(
    'routes protected %s reads with browser credentials',
    (variant) => {
      const path = '/api/annotation-images/7/99261ab9-c250-4dfc-a664-f1df1b0267ca/3/' + variant
      expect(resolveRoot(path)).toMatchObject({
        targetType: 'phoenix',
        requestHeaderPolicy: 'graphql-browser-clean',
        pathname: path,
      })
    },
  )

  it.each(['post', 'comment'])('routes protected %s attachments to Phoenix', (owner) => {
    const path = `/api/submission-attachments/7/99261ab9-c250-4dfc-a664-f1df1b0267ca/${owner}/3`
    expect(resolveRoot(path)).toMatchObject({
      targetType: 'phoenix',
      requestHeaderPolicy: 'graphql-browser-clean',
      pathname: path,
    })
    expect(resolveRoot(path + '/extra').targetType).toBe('not-found')
  })

  it.each(['session', 'locator'])(
    'accepts Widget %s account requests only by POST on the platform origin',
    (resource) => {
      const pathname = `/api/widgets/w_9zaWb1VCUXWQjrDxTpPx5g/${resource}/account`
      expect(
        resolvePublicRoute({ hostname: 'groupher.com', pathname, method: 'POST' }),
      ).toMatchObject({
        targetType: 'phoenix',
        requestHeaderPolicy: 'graphql-browser-clean',
      })
      expect(resolveRoot(pathname).targetType).toBe('not-found')
      expect(
        resolvePublicRoute({
          hostname: 'talk.example.com',
          customDomainCommunities: { 'talk.example.com': 'home' },
          pathname,
          method: 'POST',
        }).targetType,
      ).not.toBe('phoenix')
    },
  )

  it('keeps health isolated to the router', () => {
    expect(resolveRoot('/health').targetType).toBe('health')
    expect(resolveRoot('/health/dash').targetType).toBe('not-found')
    expect(
      resolvePublicRoute({ hostname: 'groupher.com', pathname: '/health', method: 'POST' })
        .targetType,
    ).toBe('not-found')
  })

  it.each(['/api/auth', '/api/auth/session'])('routes Auth %s', (pathname) => {
    expect(resolveRoot(pathname).targetType).toBe('auth')
  })

  it('routes the browser endpoint and rejects the retired API path', () => {
    expect(resolveRoot('/api/graphql').targetType).toBe('not-found')
    expect(resolveRoot('/graphql')).toEqual({
      routeClass: 'phoenix',
      targetType: 'phoenix',
      pathname: '/graphql',
      requestHeaderPolicy: 'graphql-browser-clean',
    })
  })

  it('routes the public Widget path before any token header cleanup', () => {
    const route = resolvePublicRoute({
      hostname: 'groupher.com',
      pathname: '/api/widget/graphql',
    })
    expect(route.requestHeaderPolicy).toBe('widget-public')
    expect(resolveRoot('/widget/post/1').targetType).toBe('community')
  })

  it('keeps slugify in Community', () => {
    expect(resolveRoot('/api/utils/slugify').targetType).toBe('community')
  })

  it.each([
    '/home/post/a.md',
    '/home/doc/xyz/123.md',
    '/home/feed.xml',
    '/home/blog/feed.xml',
    '/home/llms.txt',
  ])('routes Press output %s', (pathname) => {
    expect(resolveRoot(pathname)).toMatchObject({
      targetType: 'press',
      requestHeaderPolicy: 'public-output',
    })
  })

  it.each(['/landing/feed.xml', '/landing/feed.json', '/landing/sitemap.xml', '/landing/llms.txt'])(
    'keeps Press output for the landing community at %s',
    (pathname) => {
      expect(resolveRoot(pathname)).toMatchObject({
        targetType: 'press',
        requestHeaderPolicy: 'public-output',
      })
    },
  )

  it.each([
    '/home/dashboard',
    '/home/dashboard/settings',
    '/home/dash/overview',
    '/apply',
    '/apply/start',
    '/api/artiment/post',
    '/api/content/unknown',
    '/api/docs/import/start',
    '/api/internal/docs-import/status',
    '/api/revalidate/community',
    '/api/unknown',
  ])('keeps removed or unknown route %s at 404', (pathname) => {
    expect(resolveRoot(pathname).targetType).toBe('not-found')
  })

  it('routes the exact same-origin publisher to Community', () => {
    expect(resolveRoot('/api/content/publish')).toMatchObject({
      targetType: 'community',
      pathname: '/api/content/publish',
      requestHeaderPolicy: 'pass-through',
    })
    expect(resolveRoot('/api/content/publish/unknown').targetType).toBe('not-found')
    expect(
      resolvePublicRoute({
        hostname: 'talk.example.com',
        pathname: '/api/content/publish',
        customDomainCommunities: { 'talk.example.com': 'dev' },
      }),
    ).toMatchObject({
      targetType: 'community',
      pathname: '/api/content/publish',
      communitySlug: 'dev',
    })
  })

  it('routes a valid first segment to Community', () => {
    expect(resolveRoot('/home/post/123')).toEqual({
      routeClass: 'community',
      targetType: 'community',
      pathname: '/home/post/123',
      requestHeaderPolicy: 'pass-through',
      communitySlug: 'home',
    })
  })

  it.each(['/Home', '/1home', '/_vite/app.js'])('rejects invalid first segment %s', (pathname) => {
    expect(resolveRoot(pathname).targetType).toBe('not-found')
  })
})

describe('custom community domains', () => {
  const resolveCustom = (pathname: string) =>
    resolvePublicRoute({
      hostname: 'talk.example.com',
      pathname,
      customDomainCommunities: { 'talk.example.com': 'home' },
    })

  it('routes browser GraphQL on community domains to the browser pipeline', () => {
    expect(resolveCustom('/graphql')).toEqual({
      routeClass: 'phoenix',
      communitySlug: 'home',
      targetType: 'phoenix',
      pathname: '/graphql',
      requestHeaderPolicy: 'graphql-browser-clean',
    })
  })

  it.each([
    ['/', '/home'],
    ['/post/123', '/home/post/123'],
  ])('routes %s to Community as %s', (pathname, internalPath) => {
    expect(resolveCustom(pathname)).toEqual({
      routeClass: 'community',
      targetType: 'community',
      pathname: internalPath,
      requestHeaderPolicy: 'pass-through',
      communitySlug: 'home',
    })
  })

  it('keeps the Community-owned slugify API at its root route', () => {
    expect(resolveCustom('/api/utils/slugify')).toEqual({
      routeClass: 'custom-community-tool',
      targetType: 'community',
      pathname: '/api/utils/slugify',
      requestHeaderPolicy: 'pass-through',
      communitySlug: 'home',
    })
  })

  it.each([
    ['/feed.xml', '/home/feed.xml'],
    ['/post/a.md', '/home/post/a.md'],
    ['/doc/xyz/123.md', '/home/doc/xyz/123.md'],
  ])('routes %s to Press as %s', (pathname, internalPath) => {
    expect(resolveCustom(pathname)).toEqual({
      routeClass: 'press',
      targetType: 'press',
      pathname: internalPath,
      requestHeaderPolicy: 'public-output',
      communitySlug: 'home',
    })
  })

  it('rejects unknown hosts and invalid mapped slugs', () => {
    expect(resolvePublicRoute({ hostname: 'unknown.example.com', pathname: '/' }).targetType).toBe(
      'not-found',
    )
    expect(
      resolvePublicRoute({
        hostname: 'talk.example.com',
        pathname: '/',
        customDomainCommunities: { 'talk.example.com': 'Invalid' },
      }).targetType,
    ).toBe('not-found')
  })
})

describe('dedicated MCP host', () => {
  const mcpHost = 'mcp.groupher.com'

  it.each([
    ['/.well-known/oauth-protected-resource', 'GET'],
    ['/.well-known/oauth-authorization-server', 'GET'],
    ['/authorize', 'GET'],
    ['/authorize', 'POST'],
    ['/authorize/resume', 'GET'],
    ['/oauth/token', 'POST'],
    ['/', 'POST'],
  ])('accepts %s %s on the MCP host', (pathname, method) => {
    expect(resolvePublicRoute({ hostname: mcpHost, pathname, method, mcpHost }).targetType).toBe(
      'mcp',
    )
    expect(
      resolvePublicRoute({ hostname: 'groupher.com', pathname, method, mcpHost }).targetType,
    ).toBe(pathname === '/' ? 'landing' : 'not-found')
  })

  it.each([
    '/mcp',
    '/.well-known/oauth-protected-resource/mcp',
    '/mcp/graphql',
    '/mcp/authorization/issue',
    '/_local/mcp/clients',
    '/fixture/register',
    '/api/graphql',
    '/api/widget/graphql',
    '/api/auth/session',
    '/home',
    '/mcp/',
  ])('keeps %s away from the MCP binding', (pathname) => {
    expect(resolvePublicRoute({ hostname: mcpHost, pathname, mcpHost }).targetType).toBe(
      'not-found',
    )
  })
})
