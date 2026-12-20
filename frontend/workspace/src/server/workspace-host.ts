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
    !/^\/(?:api|graphql|health|_serverFn|assets|icons|avatars|wallpaper|locales|pattern|pwa|landing|@vite|@react-refresh|@id|@fs|src|__workspace_hmr)(?:\/|$)/.test(
      pathname,
    ) &&
    !/\.[^/]+$/.test(pathname)

  if (!isPage) return new Response('Not Found', { status: 404 })

  url.hostname = url.hostname.replace(/^workspace\./, 'ws.')
  return Response.redirect(url, 308)
}
