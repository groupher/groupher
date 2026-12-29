import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import test from 'node:test'

import {
  classifyGraphqlResponse,
  graphqlPolicy,
  measureInteractions,
  verifyGraphql,
} from './bundle-browser.mjs'

const options = { activityTimeoutMs: 100, readyWaitMs: 0 }
const open = {
  id: 'open-menu',
  selector: '#trigger',
  action: 'click',
  assertion: { type: 'visible', selector: '#menu' },
}

function fixture(menuVisible = false) {
  const calls = []
  const target = {
    isVisible: async () => menuVisible,
    click: async () => {
      menuVisible = true
      calls.push('click')
    },
    press: async (key) => {
      menuVisible = false
      calls.push(key)
    },
    waitFor: async ({ state }) => assert.equal(menuVisible, state === 'visible'),
  }
  return {
    calls,
    page: { locator: () => ({ first: () => target }) },
    network: {
      beginInteraction: (id) => calls.push(id),
      endInteraction: () => calls.push('end'),
    },
  }
}

test('empty profile steps leave the required route explicitly unmeasured', async () => {
  const { page, network, calls } = fixture()
  const result = await measureInteractions(
    page,
    { requiredInteractions: [open.id], interactions: [] },
    options,
    network,
  )
  assert.equal(result.interactionEvidence, 'unmeasured')
  assert.deepEqual(
    result.interactions.map(({ id, status }) => ({ id, status })),
    [{ id: open.id, status: 'unmeasured' }],
  )
  assert.deepEqual(calls, [])
})

test('a result that is visible before the action cannot count as evidence', async () => {
  const { page, network, calls } = fixture(true)
  const result = await measureInteractions(
    page,
    { requiredInteractions: [open.id], interactions: [open] },
    options,
    network,
  )
  assert.equal(result.interactionEvidence, 'unmeasured')
  assert.equal(result.interactions[0].status, 'failed')
  assert.match(result.interactions[0].reason, /already satisfied/)
  assert.deepEqual(calls, [open.id, 'end'])
})

test('a declared action without an explicit assertion cannot count as evidence', async () => {
  const { page, network } = fixture()
  const result = await measureInteractions(
    page,
    {
      requiredInteractions: [open.id],
      interactions: [{ ...open, assertion: undefined }],
    },
    options,
    network,
  )
  assert.equal(result.interactionEvidence, 'unmeasured')
  assert.equal(result.interactions[0].status, 'failed')
  assert.match(result.interactions[0].reason, /Missing required assertion/)
})

test('two verified UI transitions mark their distinct measured network windows', async () => {
  const { page, network, calls } = fixture()
  const close = {
    id: 'close-menu',
    selector: '#menu',
    action: 'press',
    key: 'Escape',
    assertion: { type: 'detached', selector: '#menu' },
  }
  const result = await measureInteractions(
    page,
    {
      requiredInteractions: [open.id, close.id],
      interactions: [open, close],
    },
    options,
    network,
  )
  assert.equal(result.interactionEvidence, 'measured')
  assert.deepEqual(
    result.interactions.map(({ id, status }) => [id, status]),
    [
      [open.id, 'passed'],
      [close.id, 'passed'],
    ],
  )
  assert.deepEqual(calls, [open.id, 'click', 'end', close.id, 'Escape', 'end'])
})

test('all representative routes name specific mandatory actions and postconditions', async () => {
  const matrix = JSON.parse(await readFile(new URL('bundle-routes.json', import.meta.url), 'utf8'))
  for (const route of Object.values(matrix).flat()) {
    const ids = route.interactions.filter((step) => step.assertion?.type).map(({ id }) => id)
    assert.ok(route.requiredInteractions.length > 0, route.id)
    assert.deepEqual(route.requiredInteractions, ids, route.id)
    assert.equal(new Set(ids).size, ids.length, route.id)
  }
})

const graphResponse = (operation, payload, status = 200, phase = 'first') =>
  classifyGraphqlResponse({ operation, status, payload, phase })

const challenge = (reason) => ({ errors: [{ extensions: { reasonCode: reason } }] })

test('GraphQL failure in a successful HTTP response invalidates even partial application data', () => {
  const failed = graphResponse('PagedCommunityAssets', {
    data: { pagedCommunityAssets: null },
    errors: [{ extensions: { code: 'RESOLVER_FAILED' }, message: 'must not be persisted' }],
  })
  assert.equal(failed.result, 'graphql-error')
  const result = verifyGraphql(
    graphqlPolicy({ graphql: { requiredOperations: [failed.operation] } }, {}),
    [failed],
    [],
  )
  assert.deepEqual(result.invalid, [failed])
  assert.deepEqual(result.missing, [failed.operation])
  assert.deepEqual(failed.reasons, ['RESOLVER_FAILED'])
  assert.equal(JSON.stringify(failed).includes('must not be persisted'), false)
})

test('anonymous exceptions depend on exact operation, status, phase, reason set and loaded UI', () => {
  const rule = { operation: 'ScopedViewer', reasonCodes: ['4301'], ready: '[data-loaded] article' }
  const policy = graphqlPolicy({}, { role: 'anonymous', graphql: { allowedFailures: [rule] } })
  const expected = graphResponse(rule.operation, challenge(4301))
  const wrong = [
    graphResponse('OtherViewer', challenge(4301)),
    graphResponse(rule.operation, challenge(4301), 401),
    graphResponse(rule.operation, challenge(4301), 200, 'interaction'),
    graphResponse(rule.operation, challenge('INTERNAL_ERROR')),
    graphResponse(rule.operation, { errors: [challenge(4301).errors[0], {}] }),
  ]
  assert.deepEqual(verifyGraphql(policy, [expected], []).invalid, [expected])
  const result = verifyGraphql(policy, [expected, ...wrong], policy.allowedFailures)
  assert.deepEqual(result.allowed, [{ ...expected, ready: rule.ready }])
  assert.deepEqual(result.invalid, wrong)
  assert.throws(
    () => graphqlPolicy({}, { role: 'signed-in', graphql: { allowedFailures: [rule] } }),
    /Invalid anonymous/,
  )
})

test('a missing operation or invalid envelope cannot be counted as successful', () => {
  const policy = graphqlPolicy(
    { graphql: { requiredOperations: ['DocsWorkspaceTree'] } },
    {
      graphql: { requiredOperations: ['CommunityAssetStats', 'DocsWorkspaceTree'] },
    },
  )
  const result = verifyGraphql(
    policy,
    [
      graphResponse('DocsWorkspaceTree', { data: { docsWorkspaceTree: {} } }),
      graphResponse('CommunityAssetStats', { data: [] }),
      graphResponse('OtherQuery', null),
    ],
    [],
  )
  assert.deepEqual(result.missing, ['CommunityAssetStats'])
  assert.deepEqual(
    result.invalid.map(({ result }) => result),
    ['malformed', 'malformed'],
  )
})
