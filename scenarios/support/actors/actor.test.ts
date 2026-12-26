import { expect, test } from 'bun:test'

import {
  GROUPHER_AUTH_CSRF_HEADER,
  GROUPHER_AUTH_CSRF_VALUE,
  GROUPHER_AUTH_TOKEN_COOKIE,
  GROUPHER_VIEWER_COOKIE,
} from '../../../packages/contracts/src/auth.ts'
import { GraphQLRejection, openActor } from './actor.ts'

const environment = {
  origin: 'https://community.groupher-isolated.localhost',
  instanceId: 'instance-a',
  assertCurrent: async () => {},
}

function user(alias: string) {
  return {
    alias,
    run: 'fixture',
    login: `user-${alias}`,
    instanceId: environment.instanceId,
    accessToken: () => `token-${alias}`,
  }
}

test('两个登录身份和游客各自持有独立 Cookie，固定同源和 CSRF 合同', async () => {
  const seen: string[] = []
  const transport = async (url: URL, init: RequestInit) => {
    const headers = new Headers(init.headers)
    expect(url.href).toBe(environment.origin + '/graphql')
    expect(init.redirect).toBe('error')
    expect(headers.get('origin')).toBe(environment.origin)
    expect(headers.get(GROUPHER_AUTH_CSRF_HEADER)).toBe(GROUPHER_AUTH_CSRF_VALUE)
    const cookie = headers.get('cookie') ?? ''
    seen.push(cookie)
    const alias = cookie.includes('token-owner')
      ? 'owner'
      : cookie.includes('token-member')
        ? 'member'
        : 'guest'
    return Response.json(
      {
        data: {
          sessionState: {
            isValid: alias !== 'guest',
            user: alias === 'guest' ? null : user(alias),
          },
        },
      },
      { headers: { 'Set-Cookie': `${GROUPHER_VIEWER_COOKIE}=viewer-${alias}; Path=/; HttpOnly` } },
    )
  }
  const [owner, member, guest] = await Promise.all([
    openActor(environment, user('owner'), transport),
    openActor(environment, user('member'), transport),
    openActor(environment, null, transport),
  ])
  expect(seen).toContain('')
  seen.length = 0
  for (const actor of [owner, member, guest])
    await actor.graphql('query Read { sessionState { isValid } }')
  expect(seen[0]).toContain(`${GROUPHER_AUTH_TOKEN_COOKIE}=token-owner`)
  expect(seen[0]).toContain('viewer-owner')
  expect(seen[0]).not.toContain('member')
  expect(seen[1]).toContain('token-member')
  expect(seen[1]).toContain('viewer-member')
  expect(seen[1]).not.toContain('owner')
  expect(seen[2]).toBe(`${GROUPHER_VIEWER_COOKIE}=viewer-guest`)
  expect(JSON.stringify(owner)).not.toContain('token-owner')
  owner.close()
  await expect(owner.graphql('query Read { sessionState { isValid } }')).rejects.toThrow('已关闭')
  expect(seen).toHaveLength(3)
  member.close()
  guest.close()
})

test('错实例、伪造 origin 和环境变化均在发出请求前拒绝', async () => {
  let calls = 0
  const transport = async () => {
    calls++
    return Response.json({})
  }
  for (const input of [
    { ...environment, instanceId: 'instance-b' },
    { ...environment, origin: 'http://127.0.0.1:4001' },
    { ...environment, origin: 'https://community.groupher.localhost.evil.invalid' },
    {
      ...environment,
      assertCurrent: async () => {
        throw new Error('环境已变化')
      },
    },
  ]) {
    await expect(openActor(input, user('owner'), transport)).rejects.toThrow()
  }
  expect(calls).toBe(0)
})

test('拒绝错账号、匿名串入登录态、越域 Cookie、错误响应和带私密内容的异常', async () => {
  const login = { data: { sessionState: { isValid: true, user: { login: 'user-owner' } } } }
  await expect(
    openActor(environment, user('member'), async () => Response.json(login)),
  ).rejects.toThrow('账号不符')
  await expect(openActor(environment, null, async () => Response.json(login))).rejects.toThrow(
    '账号不符',
  )
  const invalid = [
    async () =>
      Response.json(login, {
        headers: { 'Set-Cookie': 'groupher-viewer=x; Domain=groupher.localhost' },
      }),
    async () => new Response('secret', { status: 302 }),
    async () => Response.json({ ...login, errors: [{ message: 'secret' }] }),
    async () => new Response('secret', { headers: { 'Content-Type': 'application/json' } }),
    async () => {
      throw new Error('secret')
    },
  ]
  for (const transport of invalid) {
    const message = await openActor(environment, user('owner'), transport).then(
      () => 'unexpected success',
      (error: Error) => error.message,
    )
    expect(message).toMatch(/^System /)
    expect(message).not.toContain('secret')
  }
})

test('业务拒绝只暴露数字码，不附带响应或异常详情', async () => {
  let calls = 0
  const actor = await openActor(environment, null, async () =>
    Response.json(
      calls++ === 0
        ? { data: { sessionState: { isValid: false, user: null } } }
        : { errors: [{ message: 'private-response', extensions: { code: 4301 } }] },
    ),
  )
  const error = await actor
    .graphql('mutation Vote { upvotePost { commandId } }')
    .catch((failure: unknown) => failure)
  expect(error).toBeInstanceOf(GraphQLRejection)
  expect(JSON.stringify(error)).toBe('{"code":4301}')
  expect(String(error)).not.toContain('private-response')
})
