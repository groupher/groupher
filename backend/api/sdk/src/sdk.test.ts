import { describe, expect, test } from 'vitest'

import { createApiSdk, ApiSdkError, type GraphQLTransport } from './index.ts'

type CapturedCall = {
  url: string
  authorization: string | null
  body: {
    query?: string
    variables?: Record<string, unknown>
    action?: string
  }
}

function capture(handler: (call: CapturedCall) => Response): {
  calls: CapturedCall[]
  transport: GraphQLTransport
} {
  const calls: CapturedCall[] = []
  return {
    calls,
    transport: async (url, init) => {
      const call: CapturedCall = {
        url: String(url),
        authorization: new Headers(init?.headers).get('authorization'),
        body: JSON.parse(String(init?.body)),
      }
      calls.push(call)
      return handler(call)
    },
  }
}

describe('api sdk graphql calls', () => {
  test('uses the host endpoint and keeps each call credential separate', async () => {
    const { calls, transport } = capture(() =>
      Response.json({
        data: { sessionState: { isValid: true, user: { login: 'alice' } } },
      }),
    )
    const sdk = createApiSdk({
      endpoint: 'https://api.example.test/graphql',
      graphqlTransport: transport,
    })

    await sdk.viewer({ token: 'alice-token' })
    await sdk.viewer({ token: 'bob-token' })

    expect(calls.map((call) => call.url)).toEqual([
      'https://api.example.test/graphql',
      'https://api.example.test/graphql',
    ])
    expect(calls.map((call) => call.authorization)).toEqual([
      'Bearer alice-token',
      'Bearer bob-token',
    ])
    expect(calls[0]?.body.query).toContain('query CurrentUser')
  })

  test.each([
    [401, 'SERVICE_TOKEN_INVALID'],
    [403, 'API_ORIGIN_INVALID'],
    [503, 'SERVICE_JWKS_UNAVAILABLE'],
  ])('preserves HTTP %i with the upstream GraphQL code', async (status, code) => {
    const sdk = createApiSdk({
      endpoint: 'https://api.example.test/graphql',
      graphqlTransport: async () =>
        Response.json(
          { errors: [{ message: 'GraphQL request failed', extensions: { code } }] },
          { status },
        ),
    })

    await expect(sdk.viewer({ token: 'token' })).rejects.toMatchObject({ code, status })
  })

  test('surfaces the backend business code and message', async () => {
    const sdk = createApiSdk({
      endpoint: 'https://api.example.test/graphql',
      graphqlTransport: async () =>
        Response.json({
          errors: [{ message: 'Not allowed', extensions: { code: 'forbidden' } }],
        }),
    })

    const failure = await sdk.viewer({ token: 'token' }).catch((error: unknown) => error)
    expect(failure).toBeInstanceOf(ApiSdkError)
    expect(failure).toMatchObject({
      code: 'forbidden',
      message: 'user/current_user: Not allowed (forbidden)',
    })
  })

  test('rejects an HTTP failure without a session credential cache', async () => {
    const sdk = createApiSdk({
      endpoint: 'https://api.example.test/graphql',
      graphqlTransport: async () => new Response('', { status: 502 }),
    })

    await expect(sdk.viewer({ token: 'token' })).rejects.toMatchObject({
      code: 'graphql_http_error',
      status: 502,
    })
  })

  test('requires a credential before contacting the endpoint', async () => {
    let calls = 0
    const sdk = createApiSdk({
      endpoint: 'https://api.example.test/graphql',
      graphqlTransport: async () => {
        calls += 1
        return Response.json({ data: {} })
      },
    })

    await expect(sdk.viewer({ token: '' })).rejects.toMatchObject({ code: 'missing_credential' })
    expect(calls).toBe(0)
  })
})

describe('api sdk publisher calls', () => {
  test('posts a draft command to the host publisher endpoint', async () => {
    const { calls, transport } = capture(() =>
      Response.json({ ok: true, result: { articleId: 'article', id: 'copy', revision: 1 } }),
    )
    const sdk = createApiSdk({
      publisherEndpoint: 'https://community.localhost/api/content/publish',
      publisherTransport: transport,
    })

    const response = await sdk.createArticleDraft(
      {
        commandId: 'command-1',
        target: { community: 'demo', thread: 'post' },
        payload: {
          title: 'Draft',
          content: { format: 'markdown', markdown: 'Draft content' },
          tagIds: [],
        },
      },
      { token: 'alice-token' },
    )

    expect(await response.json()).toEqual({
      ok: true,
      result: { articleId: 'article', id: 'copy', revision: 1 },
    })
    expect(calls[0]?.url).toBe('https://community.localhost/api/content/publish')
    expect(calls[0]?.authorization).toBe('Bearer alice-token')
    expect(calls[0]?.body.action).toBe('article.create')
  })

  test('keeps a reply parent and the comment action', async () => {
    const { calls, transport } = capture(() =>
      Response.json({ ok: true, result: { commandId: 'command-1', comment: { innerId: '7' } } }),
    )
    const sdk = createApiSdk({
      publisherEndpoint: 'https://community.localhost/api/content/publish',
      publisherTransport: transport,
    })

    await sdk.replyComment(
      {
        commandId: 'command-1',
        target: {
          article: { community: 'home', thread: 'POST', innerId: '42' },
          parentId: '7',
        },
        payload: { content: { format: 'markdown', markdown: 'Reply' } },
      },
      { token: 'reader-token' },
    )

    expect(calls[0]?.body).toMatchObject({
      action: 'comment.create',
      target: { article: { innerId: '42' }, parentId: '7' },
    })
  })

  test('requires a configured publisher endpoint', async () => {
    const sdk = createApiSdk({ endpoint: 'https://api.example.test/graphql' })

    await expect(
      sdk.createComment(
        {
          commandId: 'command-1',
          target: { article: { community: 'home', thread: 'POST', innerId: '1' } },
          payload: { content: { format: 'markdown', markdown: 'Hello' } },
        },
        { token: 'token' },
      ),
    ).rejects.toMatchObject({ code: 'publisher_endpoint_missing' })
  })
})
