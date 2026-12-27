import { readFile } from 'node:fs/promises'

import {
  GROUPHER_AUTH_CSRF_HEADER,
  GROUPHER_AUTH_CSRF_VALUE,
  GROUPHER_AUTH_SIGNED_IN_COOKIE,
  GROUPHER_AUTH_TOKEN_COOKIE,
  GROUPHER_VIEWER_COOKIE,
} from '../../../packages/contracts/src/auth.ts'
import type { LocalEnvironment } from '../environment/local.ts'
import { githubTarget } from '../environment/github.ts'
import type { SeedSession } from '../seed/local.ts'

type Environment = Pick<LocalEnvironment, 'origin' | 'instanceId' | 'assertCurrent'>
type Transport = (url: URL, init: RequestInit) => Promise<Response>
type SessionState = { sessionState: { isValid: boolean; user?: { login: string } | null } }

/** 仅保留单个业务拒绝码，避免把服务端消息和请求内容带入证据。 */
export class GraphQLRejection extends Error {
  constructor(readonly code: number) {
    super('System GraphQL 操作被拒绝')
  }
}

/** 只接收当前入口签发的匿名访问标识，身份凭据始终来自本轮 Seed 会话。 */
function viewerCookie(response: Response, origin: URL, current: string) {
  for (const header of response.headers.getSetCookie()) {
    const [pair, ...attributes] = header.split(';')
    if (!pair.startsWith(GROUPHER_VIEWER_COOKIE + '=')) continue
    const value = pair.slice(GROUPHER_VIEWER_COOKIE.length + 1)
    if (!/^[a-zA-Z0-9._~-]*$/.test(value)) throw new Error('System Cookie 格式无效')
    for (const attribute of attributes) {
      const [name, scope] = attribute.trim().split('=')
      if (name.toLowerCase() === 'domain' && scope?.toLowerCase() !== origin.hostname)
        throw new Error('System Cookie 域不符')
      if (name.toLowerCase() === 'path' && scope !== '/' && scope !== '/graphql')
        throw new Error('System Cookie 路径不符')
    }
    current = value
  }
  return current
}

/** 为每个身份建立独立 GraphQL 会话，先用正式 CurrentUser 查询确认账号。 */
export async function openActor(
  environment: Environment,
  session: SeedSession | null,
  transport: Transport = fetch,
) {
  const origin = new URL(environment.origin)
  const github = origin.protocol === 'http:' ? githubTarget() : undefined
  if (
    (github
      ? github.origin !== environment.origin || github.instanceId !== environment.instanceId
      : origin.protocol !== 'https:') ||
    origin.origin !== environment.origin ||
    !/^community\.groupher(?:-[a-z0-9-]+)?\.localhost$/.test(origin.hostname) ||
    (session && session.instanceId !== environment.instanceId)
  ) {
    throw new Error('System 身份与入口不符')
  }
  const endpoint = new URL('/graphql', origin)
  let viewer = ''
  let closed = false

  const graphql = async <T extends object>(
    query: string,
    variables: Record<string, unknown> = {},
  ) => {
    if (closed) throw new Error('System 会话已关闭')
    await environment.assertCurrent()
    if (closed) throw new Error('System 会话已关闭')
    const headers = new Headers({
      'Content-Type': 'application/json',
      Origin: origin.origin,
      [GROUPHER_AUTH_CSRF_HEADER]: GROUPHER_AUTH_CSRF_VALUE,
    })
    const cookies: string[] = []
    if (session) {
      const token = session.accessToken()
      if (!/^[a-zA-Z0-9._~-]+$/.test(token)) throw new Error('System 登录凭据无效')
      cookies.push(`${GROUPHER_AUTH_TOKEN_COOKIE}=${token}`, `${GROUPHER_AUTH_SIGNED_IN_COOKIE}=1`)
    }
    if (viewer) cookies.push(`${GROUPHER_VIEWER_COOKIE}=${viewer}`)
    if (cookies.length) headers.set('Cookie', cookies.join('; '))
    let response: Response
    try {
      response = await transport(new URL(endpoint), {
        method: 'POST',
        headers,
        redirect: 'error',
        signal: AbortSignal.timeout(15_000),
        body: JSON.stringify({ query, variables }),
      })
    } catch {
      throw new Error('System GraphQL 请求失败')
    }
    if (
      response.status !== 200 ||
      response.redirected ||
      (response.url && response.url !== endpoint.href) ||
      !response.headers.get('content-type')?.includes('application/json')
    ) {
      throw new Error('System GraphQL 响应无效')
    }
    const payload = await response.json().catch(() => {
      throw new Error('System GraphQL 响应无效')
    })
    if (closed) throw new Error('System 会话已关闭')
    const code = payload?.errors?.[0]?.extensions?.code
    if (Array.isArray(payload?.errors) && payload.errors.length === 1 && Number.isSafeInteger(code))
      throw new GraphQLRejection(code)
    if (
      payload?.errors !== undefined ||
      !payload?.data ||
      typeof payload.data !== 'object' ||
      Array.isArray(payload.data) ||
      !Object.keys(payload.data).length
    ) {
      throw new Error('System GraphQL 操作失败')
    }
    viewer = viewerCookie(response, origin, viewer)
    return payload.data as T
  }

  const query = await readFile(
    new URL('../../../backend/api/sdk/gql/user/current_user.gql', import.meta.url),
    'utf8',
  )
  const { sessionState } = await graphql<SessionState>(query)
  if (
    session
      ? sessionState?.isValid !== true || sessionState.user?.login !== session.login
      : sessionState?.isValid !== false || sessionState.user != null
  ) {
    throw new Error('System 当前账号不符')
  }
  return Object.freeze({
    alias: session?.alias ?? 'guest',
    graphql,
    close() {
      closed = true
      viewer = ''
    },
  })
}
