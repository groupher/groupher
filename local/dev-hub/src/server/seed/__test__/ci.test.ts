import assert from 'node:assert/strict'
import test from 'node:test'

import { ciSeedDatabase } from '../ci.ts'

test('CI seed admits only the opted-in Actions run and its loopback database', () => {
  const valid = {
    CI: 'true', GITHUB_ACTIONS: 'true', GROUPHER_E2E_SEED: '1',
    GITHUB_RUN_ID: '123', DB_NAME: 'groupher_e2e_123', DB_HOST: '127.0.0.1',
  }
  assert.equal(ciSeedDatabase(valid), valid.DB_NAME)
  for (const key of Object.keys(valid)) {
    assert.throws(() => ciSeedDatabase({ ...valid, [key]: undefined }))
  }
  for (const overrides of [
    { CI: 'false' }, { GITHUB_ACTIONS: 'false' }, { GROUPHER_E2E_SEED: '0' },
    { GITHUB_RUN_ID: 'abc', DB_NAME: 'groupher_e2e_abc' },
    { DB_NAME: 'groupher_e2e_124' }, { DB_HOST: 'db.example' },
  ]) assert.throws(() => ciSeedDatabase({ ...valid, ...overrides }))
})
