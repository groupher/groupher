export { AUTH_ERROR, PHOENIX_BROWSER_TOKEN_CLAIMS, type TAuthErrorCode } from './auth.generated'
export { GROUPHER_AUTH_TOKEN_COOKIE } from './auth-cookie'

const AUTH_COOKIE_BASENAME = {
  callbackUrl: 'groupher-auth.callback-url',
  csrfToken: 'groupher-auth.csrf-token',
  nonce: 'groupher-auth.nonce',
  pkceCodeVerifier: 'groupher-auth.pkce.code_verifier',
  sessionToken: 'groupher-auth.session-token',
  state: 'groupher-auth.state',
  webauthnChallenge: 'groupher-auth.challenge',
} as const

export const GROUPHER_AUTH_CSRF_HEADER = 'X-Groupher-CSRF'
export const GROUPHER_AUTH_CSRF_VALUE = '1'
/** First-party anonymous ViewTracker session cookie issued by Phoenix. */
export const GROUPHER_VIEWER_COOKIE = 'groupher-viewer'
/**
 * Readable browser hint that tells frontend account stores they may probe
 * the current session with `me`.
 *
 * This cookie is intentionally not an auth credential. The Phoenix token stays
 * in `GROUPHER_AUTH_TOKEN_COOKIE` as HttpOnly, and API requests are still
 * authenticated by the server-side GraphQL proxy.
 *
 * @example
 * document.cookie.includes(`${GROUPHER_AUTH_SIGNED_IN_COOKIE}=1`)
 */
export const GROUPHER_AUTH_SIGNED_IN_COOKIE = 'groupher-auth.signed-in'

/** Returns auth cookie names for the contracts workflow. */
export const getAuthCookieNames = (secure: boolean) => {
  // `__Host-` requires Secure, Path=/, and no Domain. Auth is the only origin
  // that receives this long-lived browser Session and OAuth protocol state.
  const prefix = secure ? '__Host-' : ''

  return {
    callbackUrl: `${prefix}${AUTH_COOKIE_BASENAME.callbackUrl}`,
    csrfToken: `${prefix}${AUTH_COOKIE_BASENAME.csrfToken}`,
    nonce: `${prefix}${AUTH_COOKIE_BASENAME.nonce}`,
    pkceCodeVerifier: `${prefix}${AUTH_COOKIE_BASENAME.pkceCodeVerifier}`,
    sessionToken: `${prefix}${AUTH_COOKIE_BASENAME.sessionToken}`,
    state: `${prefix}${AUTH_COOKIE_BASENAME.state}`,
    webauthnChallenge: `${prefix}${AUTH_COOKIE_BASENAME.webauthnChallenge}`,
  }
}

/** Returns auth session cookie name for the contracts workflow. */
export const getAuthSessionCookieName = (secure: boolean): string =>
  getAuthCookieNames(secure).sessionToken

/** 精确匹配登录提示 cookie，不将相似名称或其他值视为已登录。 */
export const hasSignedInHintCookie = (cookieHeader?: string | null): boolean =>
  Boolean(
    cookieHeader?.split(';').some((item) => item.trim() === `${GROUPHER_AUTH_SIGNED_IN_COOKIE}=1`),
  )
