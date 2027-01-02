import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { closeSync, mkdtempSync, openSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'

import { monitorSessions, repoRoot } from '../../../../../../../frontend/e2e/fixtures/seed.ts'
import { prepareMonitor } from '../monitor.ts'

const phoenix = new URL('http://127.0.0.1:4001/graphql')

test('Monitor creates and logs in each actor once, with separate grant and invitation scopes', async () => {
  const calls: Record<string, unknown>[] = []
  const actors = ['owner', 'only-mcp', 'no-access', 'platform-api-only']
  const tokens = await prepareMonitor(
    'demo',
    phoenix,
    async (input) => {
      calls.push(input)
      return { accessToken: 'session-' + input.alias }
    },
    async (command, input, token) => {
      assert.equal(token, 'session-' + (command === 'admin.accept' ? input.as : 'owner'))
      calls.push({ command, ...input })
    },
  )
  assert.equal(calls.length, 18)
  assert.deepEqual(
    tokens,
    actors.map((alias) => [alias, 'session-' + alias]),
  )
  for (const command of ['user.create', 'user.login'])
    assert.deepEqual(
      calls.filter((c) => c.command === command).map((c) => c.alias),
      actors,
    )
  const invites = calls.filter((c) => c.command === 'admin.invite')
  assert.deepEqual(
    invites.map((c) => c.permissions),
    [
      { 'mcp.community.read': true },
      { 'dashboard.theme.update': true },
      { 'dashboard.theme.update': true },
    ],
  )
  assert.deepEqual(
    calls.filter((c) => c.command === 'admin.accept').map((c) => [c.as, c.invite]),
    invites.map((c) => [c.to, c.key]),
  )
  assert.deepEqual(
    calls.filter((c) => c.command === 'user.grant').map((c) => c.alias),
    ['owner', 'owner', 'platform-api-only'],
  )
  assert.equal(calls.at(-1)?.command, 'community.create')
  assert.match(String(calls.at(-1)?.slug), /^monitor-[0-9a-f]{12}-other$/)
})

test('Monitor stops before inviting anyone if owner login fails', async () => {
  await assert.rejects(
    prepareMonitor(
      'demo',
      phoenix,
      async () => ({}),
      async () => assert.fail(),
    ),
    /Missing or invalid monitor session/,
  )
})

test('Monitor rejects missing, duplicate, malformed or foreign sessions without exposing contents', () => {
  const run = 'e2e-monitor-12345678-a'
  const result = ['owner', 'only-mcp', 'no-access', 'platform-api-only'].map((alias) => [
    alias,
    'private-' + alias,
  ])
  const envelope = { environment: repoRoot, run, result }
  assert.deepEqual([...monitorSessions(run, JSON.stringify(envelope))], result)
  for (const invalid of [
    { ...envelope, environment: '/another/checkout' },
    { ...envelope, run: 'another-run' },
    { ...envelope, result: result.slice(1) },
    { ...envelope, result: [result[0], result[0], ...result.slice(2)] },
    { ...envelope, result: [['unknown', 'private-owner'], ...result.slice(1)] },
    { ...envelope, result: [['owner', 'private-only-mcp'], ...result.slice(1)] },
    { ...envelope, result: [['owner', ''], ...result.slice(1)] },
    { ...envelope, result: [['owner', 'private session'], ...result.slice(1)] },
    { ...envelope, result: [['owner', null], ...result.slice(1)] },
  ]) {
    assert.throws(
      () => monitorSessions(run, JSON.stringify(invalid)),
      (error: Error) => !error.message.includes('private'),
    )
  }
  assert.throws(() => monitorSessions(run, 'private-invalid-json'), /Invalid seed response/)
})

test('Monitor subprocess rejects absent or regular-file fd 3 before any setup or output', () => {
  const directory = mkdtempSync(join(tmpdir(), 'monitor-seed-'))
  const file = join(directory, 'session')
  const fd = openSync(file, 'w', 0o600)
  try {
    for (const channel of ['ignore' as const, fd]) {
      const child = spawnSync(
        process.execPath,
        ['local/dev-hub/src/server/seed/cases/monitor.ts', 'e2e-monitor-12345678-a'],
        {
          cwd: repoRoot,
          stdio: ['ignore', 'pipe', 'pipe', channel],
          encoding: 'utf8',
        },
      )
      assert.equal(child.status, 1)
      assert.equal(child.stdout, '')
      assert.equal(child.stderr, '')
    }
    assert.equal(readFileSync(file, 'utf8'), '')
  } finally {
    closeSync(fd)
    rmSync(directory, { recursive: true, force: true })
  }
})
