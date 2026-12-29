import { createMcpOAuthWorker, type Consent } from '../src/oauth.ts'
import { tokenCoordinator, type TokenEnvironment } from '../src/token-endpoint.ts'

const viewer = 'A'.repeat(43)

function fixtureWorker(resource: URL) {
  return createMcpOAuthWorker<TokenEnvironment>({
    resource,
    authSignIn: new URL('/fixture/login', resource),
    async browser(request) {
      if (request.headers.get('cookie')?.includes('cli-fixture=owner')) {
        return { login: 'cli-fixture', userId: viewer, communities: ['home'] }
      }
      return new Response(null, { status: 401 })
    },
    async grant() {
      return '1'
    },
    async exchange(_env, consent: Consent) {
      if (consent.userId !== viewer) return null
      return {
        async query<T>(document: string): Promise<T> {
          const field = document.match(/^\s*(?:query\b[^{}]*)?\{\s*(\w+)/s)?.[1]
          if (!field) throw new Error('Unexpected operation')
          const results: Record<string, unknown> = {
            authorizedCommunities: [{slug: 'home', title: 'Home', capabilities: ['analysis.web.read']}],
            sessionState: { isValid: true, user: { login: 'cli-fixture' } },
            analysisTrendsOverview: {
              status: 'ok',
              range: { days: 7, startAt: '0', endAt: '604800000' },
              summary: { pageviews: { value: 42 }, visitors: { value: 12 } },
            },
            analysisTrendPages: { status: 'ok', items: [], error: null },
            analysisTrendSources: { status: 'ok', items: [], error: null },
            analysisTrendTraffic: { status: 'ok', timezone: 'UTC', cells: [], error: null },
          }
          return { [field]: results[field] } as T
        },
      }
    },
    async cancel() {},
    async lifecycle(_env, consent) {
      return consent.userId === viewer
    },
  })
}

export const McpTokens = tokenCoordinator<TokenEnvironment>((request, env, state) =>
  fixtureWorker(new URL('/', request.url)).processToken(request, env, state),
)

export default {
  async fetch(
    request: Request,
    env: TokenEnvironment,
    context: Parameters<ReturnType<typeof fixtureWorker>['fetch']>[2],
  ) {
    const url = new URL(request.url)
    const worker = fixtureWorker(new URL('/', url))
    if (url.pathname === '/fixture/register' && request.method === 'POST') {
      const { redirectUri } = (await request.json()) as { redirectUri: string }
      const client = await worker.registerClient(env, 'Codex CLI fixture', redirectUri)
      return Response.json({ clientId: client.clientId })
    }
    return worker.fetch(request, env, context)
  },
}
