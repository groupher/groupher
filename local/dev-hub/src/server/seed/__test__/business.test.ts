import assert from 'node:assert/strict'
import test from 'node:test'

import { runBusinessOperation, sdkRequest } from '../graphql.ts'

const phoenix = new URL('http://127.0.0.1:4001/graphql')

function stubFetch(login: string | null, data: unknown) {
  const calls: { authorization: string | null; query: string }[] = []
  const fetcher = async (_url: URL | RequestInfo, init?: RequestInit) => {
    const query = String(JSON.parse(String(init?.body)).query)
    calls.push({
      authorization: new Headers(init?.headers).get('authorization'),
      query,
    })
    if (query.includes('query CurrentUser'))
      return Response.json({
        data: {
          sessionState: login ? { isValid: true, user: { login } } : { isValid: false, user: null },
        },
      })
    return Response.json({ data })
  }
  return { calls, fetcher }
}

test('runs the formal business document between prepare and result bookkeeping', async () => {
  const { calls, fetcher } = stubFetch('alice', {
    createCommunityAdminRequest: { id: 'request', revision: 1, status: 'pending' },
  })
  const ledger: Record<string, unknown>[] = []
  const result = await runBusinessOperation(
    'admin.invite',
    { community: 'demo', by: 'alice', to: 'bob' },
    'alice-token',
    phoenix,
    async (input) => {
      ledger.push(input)
      if (input.command === 'sdk.result')
        return { command: 'sdk.result', alias: input.alias, commandId: input.commandId }
      return {
        variables: {
          communityRef: 'demo',
          subjectLogin: 'bob',
          type: 'admin',
          permissions: {},
          commandId: 'command-1',
        },
        existing: null,
      }
    },
    fetcher,
  )

  assert.deepEqual(result, { command: 'sdk.result', alias: 'alice', commandId: 'command-1' })
  assert.equal(calls.length, 2)
  assert.equal(calls[0]?.authorization, 'Bearer alice-token')
  assert.match(calls[1]?.query ?? '', /createCommunityAdminRequest/)
  assert.equal(calls[1]?.authorization, 'Bearer alice-token')
  assert.deepEqual(ledger[0], {
    community: 'demo',
    by: 'alice',
    to: 'bob',
    command: 'sdk.prepare',
    operation: 'admin.invite',
    alias: 'alice',
    login: 'alice',
  })
})

test('returns a prepared existing result without repeating the mutation', async () => {
  const { calls, fetcher } = stubFetch('alice', {})
  const existing = { id: 'already-created' }
  const result = await runBusinessOperation(
    'community.create',
    { owner: 'alice' },
    'alice-token',
    phoenix,
    async () => ({ variables: {}, existing }),
    fetcher,
  )

  assert.equal(result, existing)
  assert.equal(calls.length, 1)
})

test('rejects an invalid viewer before preparing an operation key', async () => {
  const { calls, fetcher } = stubFetch(null, {})
  let prepared = false
  await assert.rejects(
    runBusinessOperation(
      'community.create',
      { owner: 'alice' },
      'invalid-token',
      phoenix,
      async () => {
        prepared = true
        return { variables: {} }
      },
      fetcher,
    ),
    /A valid user Bearer is required/,
  )
  assert.equal(prepared, false)
  assert.equal(calls.length, 1)
})

test('sends business and local Seed operations to distinct paths with distinct credentials', async () => {
  const calls: Array<{ pathname: string; token: string | null; localSecret: string | null }> = []
  const fetcher: typeof fetch = async (input, options) => {
    const address = new URL(String(input))
    const headers = new Headers(options?.headers)
    calls.push({
      pathname: address.pathname,
      token: headers.get('authorization'),
      localSecret: headers.get('x-groupher-local-test'),
    })
    return Response.json({ data: { fixture: { id: 'fixture-1' } } })
  }
  await sdkRequest(phoenix, 'community/create_community', {}, { token: 'user-test' }, fetcher)
  await sdkRequest(phoenix, 'dev/list_seed_users', {}, { localSecret: 'local-test' }, fetcher)

  assert.deepEqual(calls, [
    { pathname: '/graphql', token: 'Bearer user-test', localSecret: null },
    { pathname: '/seed/graphql', token: null, localSecret: 'local-test' },
  ])
})
