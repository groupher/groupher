import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import test from 'node:test'

import { repoRoot, themeSessions } from '../../../../../../../frontend/e2e/fixtures/seed.ts'
import { parseLocalTestCommand, runLocalTestCommand } from '../../../local-test-command.ts'
import { mapSeedCommand } from '../../cli.ts'
import { prepareCase } from '../prepare.ts'
import { assertPreparedRole, themeSeedRoles } from '../roles.ts'

test('named cases map to managed fixture commands', () => {
  for (const [name, command] of [
    ['theme-edit-permission', 'case.theme-edit-permission'],
    ['admin-invitation-pending', 'case.admin-invitation-pending'],
    ['admin-invitation-accepted', 'case.admin-invitation-accepted'],
  ]) {
    const input = ['case', name, '--run', 'demo', '--community', 'demo-community']
    assert.equal(parseLocalTestCommand(mapSeedCommand(input)).command, command)
    assert.throws(() => parseLocalTestCommand(mapSeedCommand(input.slice(0, 4))), /community/)
  }
})

test('permission case roles default to the complete CLI contract and reject ambiguous declarations', () => {
  assert.deepEqual(themeSeedRoles(), ['editor', 'limited'])
  assert.deepEqual(themeSeedRoles('owner'), [])
  assert.deepEqual(themeSeedRoles('owner,limited'), ['limited'])
  for (const roles of ['', 'editor', 'owner,owner', 'owner,member', 'owner,editor,']) {
    assert.throws(() => themeSeedRoles(roles), /roles/)
    assert.throws(() =>
      parseLocalTestCommand(
        mapSeedCommand([
          'case',
          'theme-edit-permission',
          '--run',
          'demo',
          '--community',
          'demo',
          '--roles',
          roles,
        ]),
      ),
    )
  }
  const parsed = parseLocalTestCommand(
    mapSeedCommand([
      'case',
      'theme-edit-permission',
      '--run',
      'demo',
      '--community',
      'demo',
      '--roles',
      'owner,limited',
    ]),
  )
  assert.equal(parsed.options.roles, 'owner,limited')
})

test('undeclared roles fail before browser creation or login while owner and member remain available', () => {
  for (const role of ['owner', 'member']) assert.doesNotThrow(() => assertPreparedRole(role, []))
  for (const role of ['editor', 'limited'])
    assert.throws(() => assertPreparedRole(role, []), /not declared/)
  assert.doesNotThrow(() => assertPreparedRole('editor', ['editor']))
})

test('minimal cases skip unused users, logins and invitations without returning sessions', async () => {
  const originalFetch = globalThis.fetch
  globalThis.fetch = (async (_url: unknown, init?: RequestInit) => {
    const token = new Headers(init?.headers).get('authorization')!.slice('Bearer '.length)
    return Response.json({
      data: { sessionState: { isValid: true, user: { login: token.replace('-token', '') } } },
    })
  }) as typeof fetch
  try {
    for (const roles of ['owner', 'owner,limited', undefined]) {
      const calls: Record<string, unknown>[] = []
      const sessions: string[] = []
      const result = await prepareCase(
        'case.theme-edit-permission',
        'demo',
        'demo',
        new URL('http://127.0.0.1:4001'),
        async (input) => {
          calls.push(input)
          if (input.command === 'user.create') return { alias: input.alias, login: input.alias }
          if (input.command === 'user.login')
            return { login: input.alias, accessToken: `${input.alias}-token` }
          if (input.command === 'sdk.prepare')
            return { variables: {}, existing: { status: 'pending' } }
          return {}
        },
        roles,
        (alias, session) => {
          assert.equal(session.accessToken, `${alias}-token`)
          sessions.push(alias)
        },
      )
      const expected = ['owner', ...themeSeedRoles(roles)]
      assert.deepEqual(sessions, expected)
      assert.deepEqual(
        calls.filter((call) => call.command === 'user.create').map((call) => call.alias),
        expected,
      )
      assert.deepEqual(
        calls.filter((call) => call.command === 'user.login').map((call) => call.alias),
        expected,
      )
      assert.equal(
        calls.filter((call) => call.operation === 'admin.invite').length,
        expected.length - 1,
      )
      assert.equal(
        calls.filter((call) => call.operation === 'admin.accept').length,
        expected.length - 1,
      )
      assert.equal(JSON.stringify(result).includes('-token'), false)
      assert.deepEqual(
        Object.keys(result).sort(),
        [
          'owner',
          'community',
          ...expected.slice(1).flatMap((role) => [role, `${role}_invite`]),
        ].sort(),
      )
    }
  } finally {
    globalThis.fetch = originalFetch
  }
})

test('private theme preparation rejects a mismatched identity before delivering a session', async () => {
  for (const [profile, login] of [
    [{ alias: 'limited', login: 'private-owner' }, 'private-owner'],
    [{ alias: 'owner', login: 'private-owner' }, 'private-limited'],
    [{ alias: 'owner' }, undefined],
  ] as const) {
    let delivered = false
    await assert.rejects(
      prepareCase(
        'case.theme-edit-permission',
        'demo',
        'demo',
        new URL('http://127.0.0.1:4001'),
        async ({ command }) =>
          command === 'user.create' ? profile : { login, accessToken: 'private-token' },
        'owner',
        () => {
          delivered = true
        },
      ),
      (error: Error & { phase?: string }) =>
        error.phase === 'login-user' &&
        !String(error).includes('private') &&
        !String(error.cause).includes('private'),
    )
    assert.equal(delivered, false)
  }
})

test('legacy runner rejects role selection before Hub work while default and SDK routes remain available', async () => {
  const keys = ['CI', 'NODE_ENV', 'MIX_ENV', 'ENVIRONMENT', 'CLOUDFLARE_ENV']
  const saved = keys.map((key) => process.env[key])
  for (const key of keys) delete process.env[key]
  try {
    const args = mapSeedCommand([
      'case',
      'theme-edit-permission',
      '--run',
      'demo',
      '--community',
      'demo',
    ])
    let hubCalls = 0
    const reachedHub = new Error('test_hub_boundary')
    const hub = async () => {
      hubCalls++
      throw reachedHub
    }
    await assert.rejects(
      runLocalTestCommand([...args, '--roles', 'owner'], hub, 'http://127.0.0.1:4001'),
      /--roles requires pnpm seed/,
    )
    assert.equal(hubCalls, 0)
    await assert.rejects(
      runLocalTestCommand(args, hub, 'http://127.0.0.1:4001'),
      (error) => error === reachedHub,
    )
    await assert.rejects(
      runLocalTestCommand([...args, '--roles', 'owner'], hub, 'http://127.0.0.1:4001', true),
      (error) => error === reachedHub,
    )
    assert.equal(hubCalls, 2)
  } finally {
    keys.forEach((key, index) => {
      if (saved[index] === undefined) delete process.env[key]
      else process.env[key] = saved[index]
    })
  }
})

test('private theme delivery verifies the exact run, checkout, roles and session identities', () => {
  const run = 'e2e-12345678-abc'
  const roles = ['owner', 'limited']
  const result = roles.map((login) => [
    login,
    {
      login,
      accessToken: 'private-' + login,
      accessExpiresAt: '2030-01-01T00:00:00Z',
    },
  ])
  const envelope = { environment: repoRoot, run, result }
  assert.deepEqual([...themeSessions(run, roles, JSON.stringify(envelope))], result)
  for (const invalid of [
    { ...envelope, environment: '/foreign' },
    { ...envelope, run: 'other' },
    { ...envelope, result: result.slice(1) },
    { ...envelope, result: [result[0], result[0]] },
    { ...envelope, result: [result[0], ['editor', result[1][1]]] },
    { ...envelope, result: [result[0], ['limited', result[0][1]]] },
    {
      ...envelope,
      result: [result[0], ['limited', { login: 'limited', accessToken: 'private-limited' }]],
    },
  ]) {
    assert.throws(
      () => themeSessions(run, roles, JSON.stringify(invalid)),
      (error: Error) => !error.message.includes('private'),
    )
  }
})

test('theme worker refuses execution without the private channel and emits no credentials', () => {
  const child = spawnSync(
    process.execPath,
    ['local/dev-hub/src/server/cli.ts', 'seed-theme-worker', 'e2e-12345678-abc', 'owner'],
    { cwd: repoRoot, stdio: ['ignore', 'pipe', 'pipe', 'ignore'], encoding: 'utf8' },
  )
  assert.equal(child.status, 1)
  assert.equal(child.stdout, '')
  assert.equal(child.stderr, '')
})
