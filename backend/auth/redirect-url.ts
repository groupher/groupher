/**
 * Implements the Redirect Url boundary inside Auth.
 *
 * Business position:
 *
 *   Browser / Gateway
 *     -> Auth module
 *     -> OAuth provider / Phoenix Accounts
 *     -> Session cookies or service token
 */

type TResolveAuthRedirectOptions = {
  baseUrl: string
  sharedDomain?: string
  url: string
}

const normalizeDomain = (domain: string): string => domain.trim().replace(/^\./, '')

const isDomainOrSubdomain = (hostname: string, domain: string): boolean => {
  return hostname === domain || hostname.endsWith(`.${domain}`)
}

/** Validates the single browser return URL accepted by the MCP login flow. */
export const isMcpLoginResume = (url: URL, sharedDomain: string | undefined): boolean => {
  const domain = normalizeDomain(sharedDomain || '')
  const states = url.searchParams.getAll('state')
  return Boolean(
    domain &&
    url.origin === `https://mcp.${domain}` &&
    url.pathname === '/authorize/resume' &&
    !url.username &&
    !url.password &&
    !url.hash &&
    [...url.searchParams.keys()].length === 1 &&
    states.length === 1 &&
    /^[A-Za-z0-9_-]{43}$/.test(states[0]),
  )
}

/** Resolves auth redirect without leaking auth routing details to callers. */
export const resolveAuthRedirect = ({
  baseUrl,
  sharedDomain,
  url,
}: TResolveAuthRedirectOptions): string => {
  try {
    const base = new URL(baseUrl)
    const redirect = new URL(url, base)
    const trustedDomain = normalizeDomain(sharedDomain || base.hostname)

    if (redirect.hostname === `workspace.${trustedDomain}`) {
      redirect.hostname = `ws.${trustedDomain}`
    }
    const isTrusted =
      redirect.protocol === base.protocol &&
      redirect.port === base.port &&
      !redirect.username &&
      !redirect.password &&
      redirect.hostname !== `dash.${trustedDomain}` &&
      isDomainOrSubdomain(redirect.hostname, trustedDomain)

    return isTrusted ? redirect.toString() : baseUrl
  } catch {
    return baseUrl
  }
}
