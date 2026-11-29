import assert from 'node:assert/strict'
import test from 'node:test'

import { LocalFixtureError } from '../../local-test-error.ts'
import { beginArticleDispatch, createLocalArticle } from '../article.ts'

test('a lost dispatch acknowledgement retries the identical attempt before sending', async () => {
  const input = { command: 'article.begin', attemptId: 'attempt', commandId: 'command' }
  const requests: Record<string, unknown>[] = []
  await beginArticleDispatch(async (value) => {
    requests.push(value)
    if (requests.length === 1) throw new Error('connection lost')
    return { status: 'dispatched', commandId: 'command' }
  }, input)
  assert.deepEqual(requests, [input, input])
})

test('an invalid acknowledgement never permits a downstream send', async () => {
  let attempts = 0
  await assert.rejects(
    beginArticleDispatch(
      async () => {
        attempts += 1
        return { status: 'dispatched', commandId: 'different-command' }
      },
      { attemptId: 'attempt', commandId: 'command' },
    ),
    /Invalid Article dispatch acknowledgement/,
  )
  assert.equal(attempts, 2)
})

test('a fixture rejection does not retry the dispatch claim', async () => {
  let attempts = 0
  await assert.rejects(
    beginArticleDispatch(
      async () => {
        attempts += 1
        throw new LocalFixtureError('local_test_article_recovery_required')
      },
      { attemptId: 'attempt' },
    ),
    LocalFixtureError,
  )
  assert.equal(attempts, 1)
})

const draft = {
  ownerLogin: 'alice',
  publish: false,
  command: {
    action: 'article.create',
    commandId: 'cmd',
    target: { community: 'demo', thread: 'post' },
    payload: {
      title: 'Draft',
      content: { format: 'markdown', markdown: 'Draft content' },
      tagIds: [],
    },
  },
} as const

test('uses the verified Bearer and claims dispatch before publishing a draft', async () => {
  const events: string[] = []
  await createLocalArticle(
    'groupher.localhost',
    new URL('http://127.0.0.1:4001/graphiql'),
    'alice-token',
    { ...draft, command: { ...draft.command, payload: { ...draft.command.payload, tagIds: [] } } },
    async () => {
      events.push('claim')
    },
    async (refs) => {
      assert.deepEqual(refs, { articleId: 'article', workingCopyId: 'copy' })
      events.push('record')
    },
    async (_root, token) => {
      assert.equal(token, 'alice-token')
      events.push('publish')
      return Response.json({ ok: true, result: { articleId: 'article', id: 'copy', revision: 1 } })
    },
    async () => {
      events.push('viewer')
      return Response.json({ data: { sessionState: { isValid: true, user: { login: 'alice' } } } })
    },
  )
  assert.deepEqual(events, ['viewer', 'claim', 'publish', 'record'])
})
