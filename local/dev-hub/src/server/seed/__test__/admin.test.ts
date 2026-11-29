import assert from 'node:assert/strict'
import test from 'node:test'

import { parseLocalTestCommand } from '../../local-test-command.ts'
import { mapSeedCommand } from '../cli.ts'

test('admin invitation and acceptance require explicit user and key', () => {
  const invite = mapSeedCommand([
    'admin',
    'invite',
    '--run',
    'demo',
    '--community',
    'demo',
    '--by',
    'owner',
    '--to',
    'editor',
    '--key',
    'editor-invite',
    '--permissions',
    'dashboard.theme.update',
  ])
  assert.equal(parseLocalTestCommand(invite).command, 'admin.invite')
  const accept = mapSeedCommand([
    'admin',
    'accept',
    '--run',
    'demo',
    '--as',
    'editor',
    '--invite',
    'editor-invite',
  ])
  assert.equal(parseLocalTestCommand(accept).command, 'admin.accept')
  assert.throws(() =>
    parseLocalTestCommand(
      mapSeedCommand(['admin', 'accept', '--run', 'demo', '--invite', 'editor-invite']),
    ),
  )
})
