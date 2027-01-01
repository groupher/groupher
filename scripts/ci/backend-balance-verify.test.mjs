import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import test from 'node:test'

import { verifyBalance } from './backend-balance-verify.mjs'

const hash = (s) => createHash('sha256').update(s).digest('hex')
function fixture(mode = 'balanced') {
  const files = Array.from({ length: 8 }, (_, i) => ({
    file: `test/${i + 1}_test.exs`,
    passed: 1,
    skipped: 1,
    excluded: 1,
  }))
  const bytes = Buffer.from(JSON.stringify({ schema: 1, files }))
  const manifest = files.map((r) => r.file)
  const plan = manifest.map((f) => [f])
  return {
    bytes,
    reports: files.map((file, i) => ({
      schema: 1,
      run: '123',
      attempt: '1',
      commit: 'a'.repeat(40),
      mode,
      reason: mode === 'balanced' ? 'enabled' : 'discovery-failed',
      baselineHash: hash(bytes),
      discoveryHash: mode === 'balanced' ? hash(JSON.stringify(manifest)) : null,
      planHash: mode === 'balanced' ? hash(JSON.stringify(plan)) : null,
      partition: i + 1,
      manifest,
      assigned: plan[i],
      actual: [
        {
          ...file,
          tests: ['passed', 'skipped', 'excluded'].map((status) => ({
            module: 'Case',
            name: status,
            status,
          })),
        },
      ],
      suiteFinished: true,
      outcome: 'success',
      exit: 0,
    })),
  }
}

test('accepts eight complete native reports in balanced and fallback modes', () => {
  for (const mode of ['balanced', 'native-fallback']) {
    const { reports, bytes } = fixture(mode)
    assert.deepEqual(
      [verifyBalance(reports, bytes).files, verifyBalance(reports, bytes).tests],
      [8, 24],
    )
  }
})

const corruptions = {
  'missing partition': (r) => r.pop(),
  'duplicate partition': (r) => {
    r[7].partition = 1
  },
  'different run': (r) => {
    r[7].run = '124'
  },
  'different attempt': (r) => {
    r[7].attempt = '2'
  },
  'different commit': (r) => {
    r[7].commit = 'b'.repeat(40)
  },
  'mixed fallback': (r) => {
    r[7].mode = 'native-fallback'
  },
  'baseline hash drift': (r) => {
    r[7].baselineHash = 'x'
  },
  'missing suite completion': (r) => {
    r[7].suiteFinished = false
  },
  'native failure': (r) => {
    r[7].exit = 2
    r[7].outcome = 'failure'
  },
  'same forged discovery hash': (r) => {
    for (const x of r) x.discoveryHash = 'x'
  },
  'same forged plan hash': (r) => {
    for (const x of r) x.planHash = 'x'
  },
  'overlapping assignment': (r) => {
    r[7].assigned = r[0].assigned
  },
  'missing actual file': (r) => {
    r[7].actual = []
  },
  'actual file outside assignment': (r) => {
    r[7].actual[0].file = r[0].actual[0].file
  },
  'duplicate native identity': (r) => {
    r[7].actual[0].tests[1] = r[7].actual[0].tests[0]
  },
  'unknown native status': (r) => {
    r[7].actual[0].tests[0].status = 'unknown'
  },
  'failed native status': (r) => {
    r[7].actual[0].tests[0].status = 'failed'
  },
  'counts conceal excluded tests': (r) => {
    r[7].actual[0].excluded = 0
  },
  'native case missing despite claimed counts': (r) => {
    r[7].actual[0].tests.pop()
  },
}
for (const [name, corrupt] of Object.entries(corruptions))
  test(`rejects ${name}`, () => {
    const { reports, bytes } = fixture()
    corrupt(reports)
    assert.throws(() => verifyBalance(reports, bytes))
  })

test('binds reports to current workflow identity', () => {
  const { reports, bytes } = fixture()
  assert.throws(
    () => verifyBalance(reports, bytes, { commit: 'b'.repeat(40) }),
    /inconsistent-commit/,
  )
})

test('fallback still rejects missing coverage, mixed planning hashes and count drift', () => {
  for (const corrupt of [
    (r) => {
      r[7].actual = []
    },
    (r) => {
      r[7].planHash = 'x'
    },
    (r) => {
      r[7].actual[0].passed = 2
    },
  ]) {
    const { reports, bytes } = fixture('native-fallback')
    corrupt(reports)
    assert.throws(() => verifyBalance(reports, bytes))
  }
})
