/** Validates the public installation identifier emitted by CMS. */
export const isWidgetPublicId = (value: string): boolean =>
  value.length === 24 && /^w_[A-Za-z0-9_-]{22}$/.test(value)

/** Routes only the stable loader and its versioned assets to Landing. */
export const isWidgetAssetPath = (pathname: string): boolean =>
  pathname === '/widget/v1.js' || pathname.startsWith('/widget/assets/')

/** Browser-facing submission routes. Publisher commands are service-to-service. */
export const widgetSubmissionRoute = (pathname: string) =>
  /^\/api\/widgets\/(w_[A-Za-z0-9_-]{22})\/(locator|uploads|session\/(?:issue|rotate|revoke))$/.exec(
    pathname,
  )

const credentialHeaders = [
  'authorization',
  'cookie',
  'x-groupher-user-authorization',
  'x-groupher-test-service-auth',
  'x-groupher-expected-account',
]

/** Rejects malformed or credentialed requests before the proxy rewrites identity headers. */
export async function validateWidgetRequest(
  request: Request,
  checkOrigin: (headers: Headers, signal: AbortSignal) => Promise<Response>,
): Promise<Response | null> {
  const url = new URL(request.url)
  const submission = widgetSubmissionRoute(url.pathname)
  const ids = url.searchParams.getAll('widgetId')
  if (submission) ids.push(submission[1]!)
  const headers = new Headers({ 'cache-control': 'no-store', vary: 'Origin' })
  if (ids.length !== 1 || !isWidgetPublicId(ids[0])) {
    return Response.json(
      { errors: [{ message: 'Invalid widget ID', extensions: { code: 'WIDGET_INVALID_ID' } }] },
      { status: 400, headers },
    )
  }
  const forbidden =
    submission?.[2] === 'uploads'
      ? credentialHeaders.filter((name) => name !== 'authorization')
      : credentialHeaders
  if (!forbidden.some((name) => request.headers.has(name))) return null

  const origin = request.headers.get('origin')
  if (origin && origin !== 'null') {
    try {
      const preflight = await checkOrigin(
        new Headers({
          origin,
          'access-control-request-method': 'POST',
          'access-control-request-headers': 'content-type',
        }),
        AbortSignal.timeout(1500),
      )
      if (
        preflight.status === 204 &&
        preflight.headers.get('access-control-allow-origin') === origin
      ) {
        headers.set('access-control-allow-origin', origin)
      }
    } catch {
      // The credential error still applies when the installation origin cannot be confirmed.
    }
  }
  return Response.json(
    {
      errors: [
        {
          message: 'Unexpected credentials for this Widget request',
          extensions: { code: 'WIDGET_MIXED_CREDENTIALS' },
        },
      ],
    },
    { status: 400, headers },
  )
}
