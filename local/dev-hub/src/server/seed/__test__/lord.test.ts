import assert from 'node:assert/strict'
import test from 'node:test'

import { localSeedRequest } from '../graphql.ts'

test('SDK bootstrap uses the same guarded lord grant in CI without a managed Hub', async () => {
  const previous = globalThis.fetch
  const calls: { url: string; body: { query: string; variables: unknown }; secret: string | null }[] = []
  globalThis.fetch = async (url, init) => {
    calls.push({ url: String(url), body: JSON.parse(String(init?.body)),
      secret: new Headers(init?.headers).get('X-Groupher-Local-Test') })
    return Response.json({ data: { grantSeedCommunityLord: { isLord: true } } })
  }
  try {
    assert.deepEqual(await localSeedRequest(new URL('http://127.0.0.1:4001/graphql'),
      'private-fixture-key', 'monitor-test', { command: 'user.grant', alias: 'owner', community: 'home', role: 'lord' }), { isLord: true })
    assert.throws(() => localSeedRequest(new URL('http://127.0.0.1:4001/graphql'), 'private-fixture-key', 'monitor-test', { command: 'user.grant', alias: 'owner', community: 'home', role: 'lord', scope: 'global' }), /cannot mix/ )
    assert.equal(calls[0]?.url, 'http://127.0.0.1:4001/seed/graphql')
    assert.equal(calls[0]?.secret, 'private-fixture-key')
    assert.match(calls[0]?.body.query ?? '', /grantSeedCommunityLord/)
    assert.deepEqual(calls[0]?.body.variables, { run: 'monitor-test', alias: 'owner', community: 'home' })
  } finally { globalThis.fetch = previous }
})
