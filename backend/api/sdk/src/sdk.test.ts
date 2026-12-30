import { describe, expect, test } from 'vitest'

import {
  createApiSdk,
  ApiSdkError,
  type GraphQLTransport,
  type ImportDecision,
  type ImportJob,
} from './index.ts'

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

  test('routes only the six user import operations and preserves the plan version', async () => {
    const job: ImportJob = {
      jobId: 'job-1',
      status: 'reviewing',
      planRevision: 5,
      expiresAt: '2026-12-30T00:00:00Z',
      progress: {},
      sourceCollections: [],
      targets: [],
      plan: null,
      errorCode: null,
      retryable: false,
      retryGeneration: null,
      actions: ['selectTargets'],
    }
    const { calls, transport } = capture(() => Response.json({ data: { importJob: job } }))
    const sdk = createApiSdk({
      endpoint: 'https://api.example.test/graphql',
      graphqlTransport: transport,
    })
    const credential = { token: 'user-token' }
    const identity = { community: 'demo', jobId: job.jobId }
    const start = {
      community: identity.community,
      commandId: 'start-command',
      source: { platform: 'github' as const, repo: 'demo/wiki', branch: 'main', contentRoot: '.' },
    }
    const select = {
      ...identity,
      planRevision: job.planRevision,
      targets: [
        {
          targetKey: 'desktop',
          sourceCollectionKeys: ['manual'],
          existingCollectionId: 'existing',
        },
        {
          targetKey: 'cloud',
          sourceCollectionKeys: ['cloud'],
          newCollectionSpec: { name: 'Cloud', slug: 'cloud', requestKey: 'new-key' },
        },
      ],
      decisions: [
        { targetKey: 'desktop', contentKey: 'welcome', action: 'confirmMapping' },
        { targetKey: 'desktop', contentKey: 'setup', action: 'confirmMappingKeepLocal' },
        { targetKey: 'cloud', contentKey: 'intro', action: 'confirmMappingUseSource' },
        {
          targetKey: 'desktop',
          sourceCollectionKey: 'manual',
          nodeKey: 'guide',
          action: 'useSource',
        },
      ] satisfies ImportDecision[],
    }
    const confirm = {
      ...identity,
      commandId: 'confirm-command',
      planRevision: job.planRevision,
      decisions: select.decisions,
    }
    const retry = { ...identity, commandId: 'retry-command', retryGeneration: 'a'.repeat(64) }

    expect(await sdk.startDocImport(start, credential)).toEqual(job)
    expect(await sdk.importJob(identity, credential)).toEqual(job)
    await sdk.selectDocImportTargets(select, credential)
    await sdk.confirmDocImport(confirm, credential)
    await sdk.retryDocImport(retry, credential)
    await sdk.cancelDocImport(identity, credential)

    expect(calls.map(({ body }) => body.variables)).toEqual([
      start,
      identity,
      select,
      confirm,
      retry,
      identity,
    ])
    expect(calls.map(({ body }) => body.query?.match(/(?:query|mutation) (\w+)/)?.[1])).toEqual([
      'StartDocImport',
      'ImportJob',
      'SelectDocImportTargets',
      'ConfirmDocImport',
      'RetryDocImport',
      'CancelDocImport',
    ])
    for (const call of calls) {
      expect(call.authorization).toBe('Bearer user-token')
      expect(call.body.query).toMatch(/\bretryGeneration\b/)
      expect(call.body.query).not.toMatch(
        /jobRef|previewRef|stageDocImport|applyDocImport|failDocImport/,
      )
    }
  })

  test('重试提交预期失败代次，旧代次被拒绝后不自动重发', async () => {
    const { calls, transport } = capture(() =>
      Response.json({
        errors: [{ message: 'Stale retry', extensions: { code: 'import_intent_conflict' } }],
      }),
    )
    const sdk = createApiSdk({
      endpoint: 'https://api.example.test/graphql',
      graphqlTransport: transport,
    })
    const variables = {
      community: 'demo',
      jobId: 'job-1',
      commandId: 'retry-command',
      retryGeneration: 'a'.repeat(64),
    }
    await expect(sdk.retryDocImport(variables, { token: 'user-token' })).rejects.toMatchObject({
      code: 'import_intent_conflict',
    })
    expect(calls).toHaveLength(1)
    expect(calls[0].body.variables).toEqual(variables)
    expect(calls[0].body.query).toContain('$retryGeneration: String!')
    expect(calls[0].body.query).toContain('retryGeneration: $retryGeneration')
  })

  test('leaves stale import plans rejected without automatically resubmitting', async () => {
    const { calls, transport } = capture(() =>
      Response.json({
        errors: [{ message: 'Stale plan', extensions: { code: 'import_intent_conflict' } }],
      }),
    )
    const sdk = createApiSdk({
      endpoint: 'https://api.example.test/graphql',
      graphqlTransport: transport,
    })
    await expect(
      sdk.confirmDocImport(
        { community: 'demo', jobId: 'job-1', planRevision: 3, commandId: 'submit', decisions: [] },
        { token: 'user-token' },
      ),
    ).rejects.toMatchObject({ code: 'import_intent_conflict' })
    expect(calls).toHaveLength(1)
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
