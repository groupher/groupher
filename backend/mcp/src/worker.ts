import type { JWK } from 'jose'

import { createMcpBrowserGrant } from './browser-grant.ts'
import { mcpRequestId } from './client.ts'
import { createMcpDelegationExchange } from './delegation.ts'
import { createFeedbackReferences } from './feedback.ts'
import { createMcpInsightsDelivery } from './insights-delivery.ts'
import { createMcpOAuthWorker } from './oauth.ts'
import { tokenCoordinator, type TokenEnvironment } from './token-endpoint.ts'

interface Env extends TokenEnvironment {
  OAUTH_KV: unknown
  MCP_RESOURCE: string
  MCP_AUTH_SIGN_IN_URL: string
  MCP_PROOF_PRIVATE_JWK: string
  MCP_INSIGHTS_ENABLED?: string
  MCP_INSIGHTS_FEEDBACK_ENABLED?: string
  MCP_RELEASE?: string
  PHOENIX_BROWSER_GRAPHQL: string
  PHOENIX_MCP_GRAPHQL: string
  SERVICE_AUTH_TOKEN_ENDPOINT: string
  SERVICE_AUTH_CLIENT_ID: string
  SERVICE_AUTH_CLIENT_SECRET: string
}

let insightsDelivery:
  | {
      tokenEndpoint: string
      phoenixEndpoint: string
      clientId: string
      clientSecret: string
      delivery: ReturnType<typeof createMcpInsightsDelivery>
    }
  | undefined

let feedbackReferences:
  | { issuer: string; seed: string; bind: ReturnType<typeof createFeedbackReferences> }
  | undefined

function configuredFeedback(issuer: string, seed: string) {
  if (feedbackReferences?.issuer !== issuer || feedbackReferences.seed !== seed) {
    feedbackReferences = { issuer, seed, bind: createFeedbackReferences(seed, issuer) }
  }
  return feedbackReferences.bind
}

function configuredInsights(env: Env, issuer: string, seed: string) {
  if (env.MCP_INSIGHTS_ENABLED !== 'true') return

  if (
    insightsDelivery?.tokenEndpoint !== env.SERVICE_AUTH_TOKEN_ENDPOINT ||
    insightsDelivery.phoenixEndpoint !== env.PHOENIX_MCP_GRAPHQL ||
    insightsDelivery.clientId !== env.SERVICE_AUTH_CLIENT_ID ||
    insightsDelivery.clientSecret !== env.SERVICE_AUTH_CLIENT_SECRET
  ) {
    insightsDelivery = {
      tokenEndpoint: env.SERVICE_AUTH_TOKEN_ENDPOINT,
      phoenixEndpoint: env.PHOENIX_MCP_GRAPHQL,
      clientId: env.SERVICE_AUTH_CLIENT_ID,
      clientSecret: env.SERVICE_AUTH_CLIENT_SECRET,
      delivery: createMcpInsightsDelivery({
        tokenEndpoint: new URL(env.SERVICE_AUTH_TOKEN_ENDPOINT),
        phoenixEndpoint: new URL(env.PHOENIX_MCP_GRAPHQL),
        serviceClientId: env.SERVICE_AUTH_CLIENT_ID,
        serviceClientSecret: env.SERVICE_AUTH_CLIENT_SECRET,
      }),
    }
  }
  return {
    release: env.MCP_RELEASE,
    deliverCalls: insightsDelivery.delivery.deliverCalls,
    feedback:
      env.MCP_INSIGHTS_FEEDBACK_ENABLED === 'true'
        ? {
            bind: configuredFeedback(issuer, seed),
            deliver: insightsDelivery.delivery.deliverFeedback,
          }
        : undefined,
  }
}

export function configuredWorker(env: Env, requestId?: string) {
  const resource = new URL(env.MCP_RESOURCE)
  if (
    resource.protocol !== 'https:' ||
    resource.href !== resource.origin + '/mcp' ||
    !env.SERVICE_AUTH_CLIENT_ID ||
    !env.SERVICE_AUTH_CLIENT_SECRET ||
    !env.MCP_TOKENS ||
    !env.OAUTH_KV
  ) {
    throw new Error('Incomplete MCP Worker configuration')
  }
  const browser = createMcpBrowserGrant({
    phoenixGraphql: new URL(env.PHOENIX_BROWSER_GRAPHQL),
    origin: resource.origin,
  })
  const proofKey = JSON.parse(env.MCP_PROOF_PRIVATE_JWK) as JWK
  if (proofKey?.kty !== 'EC' || proofKey.crv !== 'P-256' || !proofKey.d) {
    throw new Error('Invalid MCP proof signing key')
  }
  const delegation = createMcpDelegationExchange({
    issuer: resource.origin,
    proofKey,
    tokenEndpoint: new URL(env.SERVICE_AUTH_TOKEN_ENDPOINT),
    phoenixEndpoint: new URL(env.PHOENIX_MCP_GRAPHQL),
    serviceClientId: env.SERVICE_AUTH_CLIENT_ID,
    serviceClientSecret: env.SERVICE_AUTH_CLIENT_SECRET,
  })
  return createMcpOAuthWorker<Env>({
    resource,
    authSignIn: new URL(env.MCP_AUTH_SIGN_IN_URL),
    ...browser,
    exchange: (_env, consent, queryId) => delegation.exchange(consent, queryId),
    grant: (request, _env, consent) => delegation.issue(request, consent),
    cancel: (_env, consent, id) => delegation.cancel(consent, id),
    lifecycle: (_env, consent, feedbackRequestId) =>
      delegation.lifecycle(consent, feedbackRequestId ?? requestId),
    insights: configuredInsights(env, resource.origin, proofKey.d),
  })
}

type WorkerContext = Parameters<ReturnType<typeof configuredWorker>['fetch']>[2]

export const McpTokens = tokenCoordinator<Env>((request, env, state) =>
  configuredWorker(env, mcpRequestId(request)).processToken(request, env, state),
)

export default {
  async fetch(request: Request, env: Env, context: WorkerContext) {
    try {
      return await configuredWorker(env).fetch(request, env, context)
    } catch {
      return new Response('MCP unavailable', {
        status: 503,
        headers: { 'Cache-Control': 'no-store' },
      })
    }
  },
}
