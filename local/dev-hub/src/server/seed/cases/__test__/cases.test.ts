import assert from 'node:assert/strict'
import test from 'node:test'

import { parseLocalTestCommand } from '../../../local-test-command.ts'
import { mapSeedCommand } from '../../cli.ts'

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
