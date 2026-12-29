import { createMcpDelegationExchange } from '../src/delegation.ts'
import { createFeedbackReferences } from '../src/feedback.ts'
import { createMcpInsightsDelivery } from '../src/insights-delivery.ts'
import { createMcpOAuthWorker } from '../src/oauth.ts'
import { tokenCoordinator, type TokenEnvironment } from '../src/token-endpoint.ts'
import localWorker, { McpTokens as LocalTokens } from '../src/worker-local.ts'

const resource = new URL('https://mcp.groupher.localhost')
const grants = new Map<string, { userId: string; community: string | null }>()
interface Env extends TokenEnvironment {
  OAUTH_KV: unknown
  PROOF_KEY: string
  REAL_PHOENIX: boolean
  FEEDBACK_ENABLED: boolean
  DISCOVERY_EXPERIMENT?: string
  ENTRY_LIMIT?: string
}
let nextId = 0

const localBindings = (env: Env) => ({
  ...env,
  MCP_RESOURCE: resource.origin,
  MCP_AUTH_SIGN_IN_URL: 'https://auth.groupher.localhost/api/auth/signin',
  MCP_PROOF_PRIVATE_JWK_B64: btoa(env.PROOF_KEY),
  MCP_LOCAL_PROVISION_TOKEN: 'local-registration-fixture',
  PHOENIX_BROWSER_GRAPHQL: 'https://phoenix.test/graphql',
  PHOENIX_MCP_GRAPHQL: 'https://phoenix.test/mcp/graphql',
  MCP_DISCOVERY_EXPERIMENT: env.DISCOVERY_EXPERIMENT,
  MCP_ENTRY_REQUESTS_PER_MINUTE: env.ENTRY_LIMIT,
  MCP_INSIGHTS_ENABLED: env.REAL_PHOENIX ? 'true' : 'false',
  MCP_INSIGHTS_FEEDBACK_ENABLED: env.FEEDBACK_ENABLED ? 'true' : 'false',
  SERVICE_AUTH_TOKEN_ENDPOINT: 'https://auth.test/oauth2/token',
  SERVICE_AUTH_CLIENT_ID: 'mcp-local',
  SERVICE_AUTH_CLIENT_SECRET: 'mcp-local-fixture-secret',
})

const delegation = (env: Env) =>
  createMcpDelegationExchange({
    issuer: resource.origin,
    proofKey: JSON.parse(env.PROOF_KEY),
    tokenEndpoint: new URL('https://auth.test/oauth2/token'),
    phoenixEndpoint: new URL('https://phoenix.test/mcp/graphql'),
    serviceClientId: 'mcp-local',
    serviceClientSecret: 'mcp-local-fixture-secret',
  })

const observation = createMcpInsightsDelivery({
  tokenEndpoint: new URL('https://auth.test/oauth2/token'),
  phoenixEndpoint: new URL('https://phoenix.test/mcp/graphql'),
  serviceClientId: 'mcp-local',
  serviceClientSecret: 'mcp-local-fixture-secret',
})

const worker = createMcpOAuthWorker<Env>({
  resource,
  authSignIn: new URL('https://auth.groupher.localhost/api/auth/signin'),
  async browser(request) {
    const userId = /(?:^|;\s*)test-user=(alice|bob)(?:;|$)/.exec(
      request.headers.get('cookie') ?? '',
    )?.[1]
    return userId
      ? {
          login: userId,
          userId: (userId === 'alice' ? 'A' : 'B').repeat(43),
          communities: userId === 'alice' ? ['home'] : [],
        }
      : new Response(null, { status: 401 })
  },
  async grant(_request, _env, consent) {
    const id = String(++nextId)
    grants.set(id, consent)
    return id
  },
  async exchange(_env, consent) {
    const grant = grants.get(consent.credentialId)
    if (!grant || grant.userId !== consent.userId) return null
    return delegation(_env).exchange(consent)
  },
  async cancel(_env, consent) {
    grants.delete(consent.credentialId)
  },
  async lifecycle(env, consent) {
    await fetch('https://fixture.test/lifecycle')
    return grants.get(consent.credentialId)?.userId === consent.userId
  },
  insights: {
    release: 'oauth-fixture',
    deliverCalls: observation.deliverCalls,
    feedback: {
      bind: createFeedbackReferences('isolated-test-fixture-only', resource.origin),
      deliver: observation.deliverFeedback,
    },
  },
})

export default {
  async fetch(request: Request, env: Env, context: Parameters<typeof worker.fetch>[2]) {
    const url = new URL(request.url)
    if (url.pathname.startsWith('/fixture/local-worker/')) {
      return localWorker.fetch(
        new Request(new URL(url.pathname.slice('/fixture/local-worker'.length), resource), request),
        localBindings(env),
        context,
      )
    }
    if (url.pathname === '/fixture/register') {
      return Response.json(
        await worker.registerClient(env, 'Local test', 'http://127.0.0.1:8610/callback'),
      )
    }
    if (url.pathname === '/fixture/authorization-count') return Response.json(grants.size)
    if (url.pathname === '/fixture/revoke' && request.method === 'POST') {
      grants.delete(url.searchParams.get('id') ?? '')
      return new Response(null, { status: 204 })
    }
    const bindings = request.headers.has('X-Fixture-Fail-Grant')
      ? fixtureBindings(request, env)
      : env
    if (env.REAL_PHOENIX) return localWorker.fetch(request, localBindings(bindings), context)
    return worker.fetch(request, bindings, context)
  },
}

function fixtureBindings(request: Request, env: Env) {
  const failCleanup = request.headers.has('X-Fixture-Fail-Cleanup')
  const failGrant = request.headers.has('X-Fixture-Fail-Grant')
  if (failCleanup || failGrant || request.headers.has('X-Fixture-Fail-Second-Write')) {
    let writes = 0
    const kv = (env as Env & { OAUTH_KV: object }).OAUTH_KV
    const failingKv = new Proxy(kv, {
      get(target, field) {
        if (!failCleanup && field === 'put')
          return async (...args: unknown[]) => {
            if (failGrant ? String(args[0]).startsWith('grant:') : ++writes === 2) {
              throw new Error('KV write unavailable')
            }
            return Reflect.apply(Reflect.get(target, field), target, args)
          }
        if (failCleanup && field === 'delete')
          return async () => {
            throw new Error('KV unavailable')
          }
        const value = Reflect.get(target, field)
        return typeof value === 'function' ? value.bind(target) : value
      },
    })
    return Object.assign({}, env, { OAUTH_KV: failingKv })
  }
  return env
}

const FixtureTokens = tokenCoordinator<Env>((request, env, state) =>
  worker.processToken(request, env, state),
)
export class McpTokens {
  constructor(
    readonly state: ConstructorParameters<typeof LocalTokens>[0],
    readonly env: Env,
  ) {}
  fetch(request: Request) {
    const env = fixtureBindings(request, this.env)
    const tokens = env.REAL_PHOENIX
      ? new LocalTokens(this.state, localBindings(env))
      : new FixtureTokens(this.state, env)
    return tokens.fetch(request)
  }
}
