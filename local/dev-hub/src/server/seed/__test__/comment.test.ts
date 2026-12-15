import assert from 'node:assert/strict'
import test from 'node:test'

import { parseLocalTestCommand } from '../../local-test-command.ts'
import { mapSeedCommand } from '../cli.ts'
import { createLocalComment } from '../comment.ts'

test('comment commands accept an article path and require a parent only for replies', () => {
  const base = [
    '--run',
    'demo',
    '--as',
    'reader',
    '--community',
    'home',
    '--thread',
    'post',
    '--article',
    '42',
    '--key',
    'first',
    '--markdown',
    'Hello world',
  ]
  assert.equal(
    parseLocalTestCommand(mapSeedCommand(['comment', 'create', ...base])).command,
    'comment.create',
  )
  assert.equal(
    parseLocalTestCommand(mapSeedCommand(['comment', 'reply', ...base, '--parent', '7'])).options
      .parent,
    '7',
  )
  assert.throws(
    () => parseLocalTestCommand(mapSeedCommand(['comment', 'reply', ...base])),
    /--parent/,
  )
  assert.throws(() =>
    parseLocalTestCommand(mapSeedCommand(['comment', 'create', ...base, '--parent', '7'])),
  )
})

test('only publishes for the user identified by the Bearer token', async () => {
  const prepared = {
    ownerLogin: 'alice',
    command: {
      action: 'comment.create' as const,
      commandId: 'command-1',
      target: { article: { community: 'home', thread: 'POST', innerId: '1' } },
      payload: { content: { format: 'markdown' as const, markdown: 'Hello' } },
    },
  }
  const url = new URL('http://127.0.0.1:4001/graphiql')
  const events: string[] = []
  const run = (login: string) =>
    createLocalComment(
      prepared,
      'test-token',
      url,
      'groupher.localhost',
      async (result) => {
        events.push('record')
        return result
      },
      async (endpoint, init) => {
        assert.equal(String(endpoint), String(url))
        assert.equal(new Headers(init?.headers).get('authorization'), 'Bearer test-token')
        return Response.json({ data: { sessionState: { isValid: true, user: { login } } } })
      },
      async (root, token, command) => {
        assert.equal(root, 'groupher.localhost')
        assert.equal(token, 'test-token')
        assert.deepEqual(command, prepared.command)
        events.push('publish')
        return Response.json({
          ok: true,
          result: { commandId: 'command-1', comment: { innerId: '7' } },
        })
      },
    )
  await assert.rejects(run('bob'), /does not identify/)
  assert.deepEqual(events, [])
  assert.deepEqual(await run('alice'), { commandId: 'command-1', commentInnerId: '7' })
  assert.deepEqual(events, ['publish', 'record'])
})
