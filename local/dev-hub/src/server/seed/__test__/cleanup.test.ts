import assert from 'node:assert/strict'
import test from 'node:test'

import { parseLocalTestCommand } from '../../local-test-command.ts'
import { mapSeedCommand } from '../cli.ts'

test('unconfirmed cleanup requires an explicit apply and reason', () => {
  const args = [
    'cleanup',
    'run',
    '--run',
    'demo',
    '--retain-unconfirmed',
    'operation',
    '--reason',
    'diagnosis',
  ]
  assert.throws(() => parseLocalTestCommand(mapSeedCommand(args)), /requires --apply/)
  const parsed = parseLocalTestCommand(mapSeedCommand([...args, '--apply']))
  assert.equal(parsed.options['retain-unconfirmed'], 'operation')
  assert.equal(parsed.options.reason, 'diagnosis')
})
