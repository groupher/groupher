import assert from 'node:assert/strict'
import test from 'node:test'

import { parseLocalTestCommand } from '../../../local-test-command.ts'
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
      const result = await prepareCase(
        'case.theme-edit-permission',
        'demo',
        'demo',
        new URL('http://127.0.0.1:4001'),
        async (input) => {
          calls.push(input)
          if (input.command === 'user.create') return { alias: input.alias }
          if (input.command === 'user.login') return { accessToken: `${input.alias}-token` }
          if (input.command === 'sdk.prepare')
            return { variables: {}, existing: { status: 'pending' } }
          return {}
        },
        roles,
      )
      const expected = ['owner', ...themeSeedRoles(roles)]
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
