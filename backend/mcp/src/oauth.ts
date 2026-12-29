import {
  AuthorizationError,
  OAuthAuthorizationServer,
  OAuthError,
  OAuthResourceServer,
  authorizationErrorRedirect,
  type OAuthHelpers,
} from '@cloudflare/workers-oauth-provider'

import { McpGraphqlError, mcpRequestId, type GraphqlClient } from './client.ts'
import { consentError, consentPage } from './consent-page.ts'
import type { createFeedbackReferences } from './feedback.ts'
import { executeMcpRequest } from './http.ts'
import type { createMcpInsightsDelivery } from './insights-delivery.ts'
import type { McpCallSummary, PhoenixObservation } from './insights.ts'
import { HOSTED_OAUTH_SCOPES } from './manifest.ts'
import { chargeMcpEntry, routeToken, type TokenEnvironment } from './token-endpoint.ts'

function validConsent(value: Consent | undefined): value is Consent {
  return (
    !!value &&
    ['userId', 'clientId', 'credentialId', 'authorizationId'].every((key) => {
      const field = value[key as keyof Consent]
      return typeof field === 'string' && field.length > 0
    })
  )
}
const tokenEndpoint = '/oauth/token'

export interface Consent {
  userId: string
  credentialId: string
  clientId: string
  authorizationId: string
}

export interface ApprovedGrant {
  userId: string
  clientId: string
  authorizationId: string
  clientName: string
  community: string | null
}

interface Browser {
  avatar?: string | null
  login: string
  userId: string
  communities: readonly string[]
}

interface OAuthOptions<Env> {
  resource: URL
  authSignIn: URL
  browser: (request: Request, env: Env) => Promise<Browser | Response>
  grant: (request: Request, env: Env, consent: ApprovedGrant) => Promise<string | null>
  exchange: (env: Env, consent: Consent, requestId: string) => Promise<GraphqlClient | null>
  cancel: (env: Env, consent: Consent, requestId: string) => Promise<void>
  lifecycle: (env: Env, consent: Consent, requestId?: string) => Promise<boolean>
  discovery?: { mode: 'summary' | 'full'; requestsPerMinute: number }
  insights?: {
    release?: string
    begin?(id: string, occurredAt: string): void
    deliverCalls(calls: readonly McpCallSummary[]): Promise<void>
    feedback?: {
      bind: ReturnType<typeof createFeedbackReferences>
      deliver: ReturnType<typeof createMcpInsightsDelivery>['deliverFeedback']
    }
  }
}

export function createMcpOAuthWorker<Env extends TokenEnvironment>({
  resource,
  authSignIn,
  browser,
  grant,
  exchange,
  lifecycle,
  cancel,
  discovery,
  insights,
}: OAuthOptions<Env>) {
  const origin = resource.origin
  const logo = resource.hostname.startsWith('mcp.')
    ? new URL(`https://ws.${resource.hostname.slice(4)}/groupher.png`)
    : null
  const server = new OAuthAuthorizationServer<Env>({
    issuer: origin,
    tokenEndpoint,
    refreshTokenTTL: 30 * 24 * 60 * 60,
    resources: [resource.href],
    scopesSupported: HOSTED_OAUTH_SCOPES,
    async tokenExchangeCallback({ props, env }) {
      if (!validConsent(props))
        throw new OAuthError('invalid_grant', { description: 'MCP authorization requires consent' })
      let active: boolean
      try {
        active = await lifecycle(env, props)
      } catch {
        throw new OAuthError('temporarily_unavailable', {
          description: 'MCP authorization status is unavailable',
          statusCode: 503,
        })
      }
      if (!active)
        throw new OAuthError('invalid_grant', { description: 'MCP authorization is inactive' })
    },
  })
  const protectedResource = new OAuthResourceServer<Env, Consent>({
    resourceMetadata: { resource: resource.href, authorization_servers: [origin] },
    requiredScopes: HOSTED_OAUTH_SCOPES,
    validateToken: (env) => async (resource, token) => {
      const validated = await server.validateToken<Consent>(resource, token, env)
      return validConsent(validated?.props) ? validated : null
    },
    handler: {
      async fetch(request, env, context) {
        if (request.method !== 'POST') {
          return new Response(null, { status: 405, headers: { Allow: 'POST' } })
        }
        if (discovery) {
          const quota = await chargeMcpEntry(
            env,
            context.props.credentialId,
            discovery.requestsPerMinute,
          )
          if (quota.status !== 204) return quota
        }
        const requestId = mcpRequestId(request)
        const graphql: GraphqlClient = {
          async query<T>(
            document: string,
            variables?: Record<string, unknown>,
            observation?: PhoenixObservation,
          ) {
            const client = await exchange(env, context.props, requestId)
            if (!client) throw new McpGraphqlError('MCP delegation was denied', 401)
            return client.query<T>(document, variables, observation)
          },
        }
        return executeMcpRequest(
          request,
          graphql,
          insights && {
            release: insights.release,
            begin: insights.begin,
            collect: (calls) => context.waitUntil(insights.deliverCalls(calls)),
            feedback: insights.feedback?.bind(
              context.props,
              () => lifecycle(env, context.props, requestId),
              insights.feedback.deliver,
            ),
          },
          discovery?.mode,
        )
      },
    },
  })

  type Context = Parameters<typeof server.fetch>[2]

  async function authorize(request: Request, env: Env) {
    const oauth = server.getOAuthApi(env)
    if (request.method !== 'GET' && request.method !== 'POST') {
      return new Response(null, { status: 405, headers: { Allow: 'GET, POST' } })
    }
    if (request.method === 'POST' && request.headers.get('Origin') !== origin) {
      return consentError(logo, '页面来源校验未通过。')
    }

    const resume = new URL(request.url).pathname === '/authorize/resume'
    if (resume && request.method !== 'GET') {
      return new Response(null, { status: 405, headers: { Allow: 'GET' } })
    }
    try {
      if (request.method === 'GET') {
        const params = new URL(request.url).searchParams
        if (
          [...params.keys()].some((key) => params.getAll(key).length > 1) ||
          !params.get('state')?.trim() ||
          (!resume && params.get('resource') !== resource.href)
        ) {
          return consentError(logo, '授权参数缺失、重复或资源地址不匹配。', new Headers(), 400)
        }
        const previous = resume ? await oauth.finishUpstream(request) : undefined
        const query = previous?.request ?? (await oauth.parseAuthRequest(request))
        if (query.codeChallengeMethod !== 'S256' || !query.codeChallenge) {
          return Response.redirect(authorizationErrorRedirect(query, 'invalid_request'), 302)
        }
        const viewer = await browser(request, env)
        if (viewer instanceof Response) {
          if (viewer.status !== 401)
            return consentError(logo, '暂时无法读取账号或社区信息。', new Headers(), viewer.status)
          if (previous) {
            previous.headers.set('Location', authorizationErrorRedirect(query, 'access_denied'))
            return new Response(null, { status: 303, headers: previous.headers })
          }

          // This upstream step establishes the Groupher login. MCP consent follows the return.
          const login = await oauth.beginUpstream(query)
          const callback = new URL('/authorize/resume', origin)
          callback.searchParams.set('state', login.state)
          const signIn = new URL(authSignIn)
          signIn.searchParams.set('callbackUrl', callback.href)
          login.headers.set('Location', signIn.href)
          return new Response(null, { status: 303, headers: login.headers })
        }

        const description = await oauth.describeConsent(query)
        const consent = await oauth.beginConsent(query)
        for (const cookie of previous?.headers.getSetCookie() ?? []) {
          consent.headers.append('Set-Cookie', cookie)
        }
        return consentPage(
          {
            clientName: description.clientName,
            redirectHost: description.redirectHost,
            redirectIsLoopback: description.redirectIsLoopback,
            handle: consent.handle,
            login: viewer.login,
            avatar: viewer.avatar,
            userId: viewer.userId,
            communities: viewer.communities,
          },
          consent.headers,
          logo,
        )
      }

      const viewer = await browser(request, env)
      if (viewer instanceof Response)
        return consentError(logo, '请检查登录状态和社区权限。', new Headers(), viewer.status)

      const form = await request.formData()
      const handle = form.get('handle')
      if (typeof handle !== 'string' || form.get('viewer') !== viewer.userId) {
        return consentError(logo, '当前登录账号与打开同意页时的账号不同。')
      }
      if (form.get('decision') === 'deny') {
        const denied = await oauth.denyConsent(request, handle)
        return new Response(null, { status: 303, headers: denied.headers })
      }

      const community = form.get('community')
      if (
        form.get('decision') !== 'allow' ||
        typeof community !== 'string' ||
        (community !== '' && !viewer.communities.includes(community))
      ) {
        return consentError(logo, '所选社区或读取权限已不可用。')
      }

      if (viewer.communities.length === 0) {
        return consentError(
          logo,
          '当前账号没有可授权的社区。连接 MCP 需要至少管理一个社区（Lord）。',
        )
      }
      const approved = await oauth.approveConsent(request, handle, { scope: HOSTED_OAUTH_SCOPES })
      const { clientId } = approved.request
      const authorizationId = crypto.randomUUID()
      const credentialId = await grant(request, env, {
        authorizationId,
        userId: viewer.userId,
        clientId,
        clientName: (await oauth.describeConsent(approved.request)).clientName,
        community: community || null,
      })
      if (!credentialId)
        return consentError(
          logo,
          'Groupher 无法签发授权，请检查当前账号的社区权限。',
          approved.headers,
        )
      const props: Consent = {
        userId: viewer.userId,
        clientId,
        credentialId,
        authorizationId,
      }
      const { redirectTo } = await oauth
        .completeAuthorization({
          request: approved.request,
          userId: viewer.userId,
          scope: HOSTED_OAUTH_SCOPES,
          metadata: {},
          props,
          revokeExistingGrants: false,
        })
        .catch(async (error: unknown) => {
          // No redirect was sent. Revoke only the credential issued for this attempt.
          await cancel(env, props, mcpRequestId(request))
          throw error
        })
      approved.headers.set('Location', redirectTo)
      return new Response(null, { status: 303, headers: approved.headers })
    } catch (error) {
      if (error instanceof AuthorizationError)
        return consentError(logo, '授权请求无效、已过期或已提交。', new Headers(), 400)
      return consentError(logo, '暂时无法完成授权，请稍后重试。', new Headers(), 503)
    }
  }

  async function tokenRequest(request: Request, env: Env) {
    try {
      return await routeToken(request, env)
    } catch {
      const headers = new Headers({ 'Cache-Control': 'no-store' })
      const requestOrigin = request.headers.get('Origin')
      if (requestOrigin) {
        headers.set('Access-Control-Allow-Origin', requestOrigin)
        headers.set('Vary', 'Origin')
      }
      return Response.json({ error: 'temporarily_unavailable' }, { status: 503, headers })
    }
  }

  return {
    processToken: (request: Request, env: Env, state: unknown) =>
      server.fetch(request, env, state as Context),
    registerClient(env: Env, name: string, redirectUri: string) {
      return registerMcpClient(server.getOAuthApi(env), name, redirectUri)
    },
    fetch(request: Request, env: Env, context: Context) {
      const url = new URL(request.url)
      if (url.origin !== origin) return new Response(null, { status: 403 })
      if (url.pathname === '/authorize' || url.pathname === '/authorize/resume') {
        return authorize(request, env)
      }
      if (url.pathname === tokenEndpoint && request.method === 'POST') {
        return tokenRequest(request, env)
      }
      if (
        url.pathname === resource.pathname ||
        url.pathname === '/.well-known/oauth-protected-resource'
      ) {
        const requestOrigin = request.headers.get('Origin')
        if (requestOrigin !== null && requestOrigin !== origin) {
          return new Response(null, { status: 403 })
        }
        return protectedResource.fetch(request, env, context)
      }
      return server.fetch(request, env, context)
    },
  }
}

/** Registers a public PKCE client through the Provider API. */
export function registerMcpClient(oauth: OAuthHelpers, name: string, redirectUri: string) {
  return oauth.createClient({
    clientName: name,
    redirectUris: [redirectUri],
    grantTypes: ['authorization_code', 'refresh_token'],
    responseTypes: ['code'],
    tokenEndpointAuthMethod: 'none',
  })
}
