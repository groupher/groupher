import assert from 'node:assert/strict'
import test from 'node:test'

import { parseLocalTestCommand } from '../../local-test-command.ts'
import { mapSeedCommand } from '../cli.ts'

test('user login works before the first community exists', () => {
  const login = (...flags: string[]) =>
    parseLocalTestCommand(mapSeedCommand(['user', 'login', '--run', 'demo', ...flags]))
  assert.equal(login('--as', 'alice', '--community', 'home').command, 'user.login')
  assert.throws(() => login('--community', 'home'), /--as/)
  assert.equal(login('--as', 'alice').command, 'user.login')
})
