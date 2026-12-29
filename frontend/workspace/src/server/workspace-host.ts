// The alias runs before the router, including in the Vite config where importing
// the application route tree would load the entire app.
const COMMUNITY_PAGES = new Set(
  `activity admins analysis assets browsing cms communities favorites footer header
   import-export integrations overview review review-bot review-queue rss settings tags threads trend
   alias alias/kanban alias/others appearance appearance/theme appearance/wallpaper
   broadcast broadcast/article changelog changelog/content changelog/layout changelog/trash
   doc doc/cover doc/editor doc/faq doc/import doc/layout doc/layout/cover doc/layout/faq
   domain domain/custom info info/logos info/other info/social kanban kanban/content kanban/layout
   monitoring monitoring/api monitoring/logs monitoring/mcp post post/content post/layout post/trash
   seo seo/twitter third-part third-part/api-tokens third-part/mcp-authorizations widgets`.split(
    /\s+/,
  ),
)

function isStaticResource(pathname: string): boolean {
  const match = /^\/(?:icons|avatars|wallpaper|locales|pattern|pwa|landing|src)\/(.+?)\/?$/.exec(
    pathname,
  )
  if (!match) return false
  return !COMMUNITY_PAGES.has(match[1]) && !/^kanban\/ticket\/[^/]+$/.test(match[1])
}

/** Checks the exact production or managed local long Workspace hostname. */
export const isWorkspaceAlias = (hostname: string): boolean =>
  hostname === 'workspace.groupher.com' ||
  /^workspace\.groupher(?:-[a-z0-9]+(?:-[a-z0-9]+)*)?\.localhost$/.test(hostname)

/** Canonicalizes the long Workspace hostname before authentication or route handling. */
export const canonicalWorkspaceResponse = (
  request: Pick<Request, 'url' | 'method' | 'headers'>,
): Response | undefined => {
  const url = new URL(request.url)
  if (!isWorkspaceAlias(url.hostname)) return undefined

  let pathname: string
  try {
    pathname = decodeURIComponent(url.pathname)
  } catch {
    return new Response('Not Found', { status: 404 })
  }

  const isPage =
    (request.method === 'GET' || request.method === 'HEAD') &&
    (request.headers.get('sec-fetch-mode') === 'navigate' ||
      (!request.headers.has('sec-fetch-mode') &&
        request.headers.get('accept')?.includes('text/html'))) &&
    !/%(?:2f|5c)/i.test(url.pathname) &&
    !/^\/(?:api|graphql|health|_serverFn|assets|@vite|@react-refresh|@id|@fs|__workspace_hmr)(?:\/|$)/.test(
      pathname,
    ) &&
    !isStaticResource(pathname) &&
    !/\.[^/]+$/.test(pathname)

  if (!isPage) return new Response('Not Found', { status: 404 })

  url.hostname = url.hostname.replace(/^workspace\./, 'ws.')
  return Response.redirect(url, 308)
}
