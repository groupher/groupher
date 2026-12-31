import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { execFileSync } from 'node:child_process'
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { buildShadow } from './auto-shadow.mjs'

const sha = (data) => createHash('sha256').update(data).digest('hex')
function fixture(t) {
  const root = mkdtempSync(join(tmpdir(), 'shadow-protocol-'))
  t.after(() => rmSync(root, { recursive: true, force: true }))
  const api = join(root, 'backend/api')
  for (const dir of ['lib', 'test/groupher_server/monitor', 'dev'])
    mkdirSync(join(api, dir), { recursive: true })
  const modules = [
    'Monitor.Findings.ApiQuery',
    'Messaging.DeliveryWindow',
    'Messaging.DeliverySchedule',
    'Messaging.DeliveryAttempt',
    'CMS.Interactions.Projection.Query',
    'CMS.Interactions.Projection.AsyncRead',
    'CMS.Interactions.DefaultViewerState',
  ]
  writeFileSync(
    join(api, 'lib/domain.ex'),
    modules
      .map((name) => `defmodule GroupherServer.${name} do\n def run(), do: :ok\nend`)
      .join('\n'),
  )
  writeFileSync(
    join(api, 'test/consumer_test.exs'),
    'defmodule ConsumerTest do\n def run(), do: GroupherServer.Monitor.Findings.ApiQuery.run()\nend',
  )
  writeFileSync(
    join(api, 'test/groupher_server/monitor/contract_test.exs'),
    'defmodule ContractTest do\n def unrelated(), do: :ok\nend',
  )
  const files = Object.fromEntries(
    [
      'lib/domain.ex',
      'test/consumer_test.exs',
      'test/groupher_server/monitor/contract_test.exs',
    ].map((p) => [p, sha(readFileSync(join(api, p)))]),
  )
  const archive = join(root, 'baseline.tar')
  execFileSync('tar', ['-cf', archive, '-C', root, 'backend'])
  const bin = join(root, 'bin')
  mkdirSync(bin)
  writeFileSync(
    join(bin, 'git'),
    `#!/usr/bin/env node\nif(process.argv[2]==='rev-parse') console.log('${'a'.repeat(40)}'); else if(process.argv[2]==='archive') process.stdout.write(require('node:fs').readFileSync(${JSON.stringify(archive)})); else process.exit(1)\n`,
  )
  chmodSync(join(bin, 'git'), 0o755)
  const originalPath = process.env.PATH
  process.env.PATH = bin + ':' + originalPath
  t.after(() => {
    process.env.PATH = originalPath
  })
  return {
    root,
    api,
    snapshot: {
      head: 'snapshot',
      files,
      tests: Object.keys(files).filter((p) => p.endsWith('_test.exs')),
    },
    changed: ['backend/api/lib/domain.ex'],
    workspace: {
      baseCommit: 'a'.repeat(40),
      candidateCommit: 'a'.repeat(40),
      workspaceDigest: 'patch',
    },
    version: 'tool-version',
    id: 'run-1',
    full: false,
  }
}

test('irrelevant changes skip analysis and retain identity and feedback-only contract', () => {
  const result = buildShadow({
    changed: ['frontend/x.ts'],
    snapshot: { head: 'head', tests: [] },
    workspace: {},
    version: 'v',
    id: 'run',
  })
  assert.deepEqual(result.files, [])
  assert.deepEqual(result.reasons, ['no-api-input-change'])
  assert.equal(result.feedbackOnly, true)
  assert.equal(result.requiresFull, true)
})
test('missing baseline and malformed changed input cannot forge a parent scope', () => {
  for (const changed of [['backend/api/lib/x.ex'], ['../bad']]) {
    const result = buildShadow({
      changed,
      root: '/missing',
      api: '/missing/backend/api',
      snapshot: { head: 'h', files: {}, tests: ['test/a_test.exs'] },
    })
    assert.deepEqual(result.requiredFiles, ['test/a_test.exs'])
    assert.ok(result.unknown.length)
  }
})
test('automatic old/new positive union and directory obligations are frozen before results', (t) => {
  const f = fixture(t)
  const result = buildShadow(f)
  assert.ok(
    !result.reasons.includes('full-native-inventory-fallback'),
    JSON.stringify(result.unknown),
  )
  assert.ok(result.files.includes('test/consumer_test.exs'))
  assert.ok(result.requiredFiles.includes('test/groupher_server/monitor/contract_test.exs'))
  assert.equal(Object.keys(result.domains).length, 3)
  assert.ok(result.domains.monitor.before['GroupherServer.Monitor.Findings.ApiQuery'])
  assert.ok(result.unknown.includes('monitor:contract-completeness-unproven'))
  assert.equal(result.workspace.workspaceDigest, 'patch')
  assert.ok(result.analysis.analyzerDigest)
})
test('source hash drift fails to complete native inventory', (t) => {
  const f = fixture(t)
  writeFileSync(join(f.api, 'lib/domain.ex'), '# changed')
  const result = buildShadow(f)
  assert.deepEqual(result.files, f.snapshot.tests.slice().sort())
  assert.ok(result.unknown.includes('source-drift'))
})

test('changed native tests are direct obligations; contract union is included in files', (t) => {
  const f = fixture(t)
  f.changed.push('backend/api/test/consumer_test.exs')
  const result = buildShadow(f)
  assert.deepEqual(result.directFiles, ['test/consumer_test.exs'])
  assert.ok(result.requiredFiles.every((p) => result.files.includes(p)))
  assert.ok(result.domains.monitor, JSON.stringify(result.unknown))
  assert.ok(result.domains.monitor.rawFiles.includes('test/consumer_test.exs'))
  assert.ok(result.analysis.changedDigest)
})
test('new unbound source fails closed without exposing child process output', (t) => {
  const f = fixture(t)
  writeFileSync(join(f.api, 'lib/new.ex'), '# unbound')
  const result = buildShadow(f)
  assert.deepEqual(result.unknown, ['source-drift'])
  assert.deepEqual(result.requiredFiles, f.snapshot.tests.slice().sort())
})

test('同基线的新补丁复用基线，当前报告失效，热态仍拒绝未绑定输入', (t) => {
  const f = fixture(t)
  const first = buildShadow(f)
  assert.deepEqual(first.analysis.cache, { baseline: 'miss', current: 'miss' })
  const file = 'test/consumer_test.exs'
  const data =
    'defmodule ConsumerTest do\n def run(), do: GroupherServer.Messaging.DeliveryAttempt.run()\nend'
  writeFileSync(join(f.api, file), data)
  f.changed.push('backend/api/' + file)
  f.snapshot.files[file] = sha(data)
  f.snapshot.head = 'next-head'
  f.workspace.workspaceDigest = 'next-workspace'
  const second = buildShadow({ ...f, id: 'next' })
  assert.deepEqual(second.analysis.cache, { baseline: 'hit', current: 'miss' })
  assert.equal(second.analysis.timings.baselineAnalyze, undefined)
  assert.ok(second.analysis.timings.currentAnalyze > 0)
  assert.deepEqual(second.directFiles, [file])
  assert.ok(second.domains.monitor.rawFiles.includes(file))
  assert.ok(
    second.domains.messaging.after['GroupherServer.Messaging.DeliveryAttempt'].consumers[file],
  )
  writeFileSync(join(f.api, file), '# unbound change')
  const drift = buildShadow(f)
  assert.ok(drift.unknown.includes('source-drift'))
  assert.deepEqual(drift.requiredFiles, f.snapshot.tests.slice().sort())
  assert.deepEqual(drift.directFiles, [file])
})
