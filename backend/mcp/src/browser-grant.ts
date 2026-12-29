import { MCP_REQUEST_ID_HEADER, mcpRequestId, upstream } from './client.ts'

interface BrowserGrantOptions {
  phoenixGraphql: URL
  origin: string
}

const browserCookie = 'groupher-auth.token'

/** Pass only the signed-in Groupher session to Phoenix. */
export function browserSessionCookie(request: Request) {
  return request.headers
    .get('Cookie')
    ?.split(';')
    .map((part) => part.trim())
    .find((part) => part.startsWith(`${browserCookie}=`))
}

export function createMcpBrowserGrant({ phoenixGraphql, origin }: BrowserGrantOptions) {
  async function graphql<T>(request: Request, query: string) {
    const cookie = browserSessionCookie(request)
    if (!cookie) return null

    const response = await upstream(phoenixGraphql, {
      method: 'POST',
      headers: {
        Cookie: cookie,
        Origin: origin,
        'X-Groupher-CSRF': '1',
        'Content-Type': 'application/json',
        [MCP_REQUEST_ID_HEADER]: mcpRequestId(request),
      },
      body: JSON.stringify({ query }),
    })
    if (response.status === 401) return null
    if (!response.ok) throw new Error('Browser GraphQL unavailable')
    const result = (await response.json()) as { data?: T; errors?: unknown[] }
    if (result.errors?.length || !result.data) throw new Error('Browser GraphQL failed')
    return result.data
  }

  return {
    async browser(request: Request) {
      const state = await graphql<{
        sessionState: {
          isValid: boolean
          delegationSubject: string | null
          user: { login: string; avatar: string | null } | null
        }
      }>(request, 'query { sessionState { isValid delegationSubject user { login avatar } } }')
      const subject = state?.sessionState.delegationSubject?.match(
        /^user:([A-Za-z0-9_-]{43})$/,
      )?.[1]
      if (!state?.sessionState.isValid || !subject || !state.sessionState.user?.login) {
        return new Response('请先登录 Groupher，再返回客户端重新发起连接。', { status: 401 })
      }
      const options = await graphql<{ credentialCommunities: { slug: string }[] }>(
        request,
        'query { credentialCommunities { slug } }',
      )
      if (!options) return new Response(null, { status: 403 })
      return {
        login: state.sessionState.user.login,
        avatar: state.sessionState.user.avatar,
        userId: subject,
        communities: options.credentialCommunities.map(({ slug }) => slug),
      }
    },
  }
}
