import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { mkdtempSync, realpathSync, rmSync, readdirSync, readFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { fileURLToPath } from 'node:url'

import { renderToStaticMarkup } from 'react-dom/server'

import { digest } from '../../../scripts/scenarios/select.mjs'
import { publication } from '../../../scripts/testgraph/publication.mjs'
import { fields } from '../../../scripts/testgraph/read.mjs'
import { readVerifications } from '../../../scripts/verification/reader.mjs'
import { openStore } from '../../../scripts/verification/store.mjs'
import { planFull } from '../../../scripts/verification/testgraph.mjs'
import { VerificationDetailView } from '../src/client/components/VerificationDetailView'
import { createQueries } from '../src/server/mcp/query'
import { verificationRoutes } from '../src/server/verification-routes'

test('同一 V3 尝试的计划、进度、首败、诊断与只读权限', async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'graph-')))
  try {
    const workspaceId = digest(root).slice(0, 16)
    const workspace = {
      workspaceId,
      baseCommit: 'a'.repeat(40),
      candidateCommit: 'b'.repeat(40),
      workspaceDigest: digest('input'),
    }
    const file = 'test/widget_test.exs'
    const row = { file, module: 'TestWidget', name: 'test private text', status: 'passed' }
    const { plan } = planFull({
      workspace,
      files: [file],
      version: digest('tool'),
      head: digest('head'),
      rows: [row],
      priority: [{ file, reasons: ['previous-failure'] }],
    })
    let current = workspace
    const records = (id, attempt) => readVerifications(root, { id, attempt, current })
    let hub = { state: 'live', services: { services: [{ id: 'community', status: 'running' }] } }
    const query = createQueries({ workspaceId, workspace: 'here', records, read: async () => hub })
    const pub = publication(root, plan, workspace)
    const { verificationId, attempt } = pub.bind
    const q = { verificationId, attempt }
    const failed = { ...row, status: 'failed', assertion: { actual: false, expected: true } }
    pub.progress([failed])
    const status = await query('devhub_status', {})
    assert.equal(status.activeCount, 1)
    assert.equal(status.active[0].verificationId, verificationId)
    const verify = 'devhub_verification',
      diag = 'devhub_diagnostics'
    const live = await query(verify, q)
    assert.equal(live.code.exunit.events.completed, 1)
    assert.equal(live.verified, false)
    pub.finish([failed], 2, true)
    const store = openStore(join(root, '.playwright/verification'))
    store.retry(pub.bind, randomUUID(), plan)
    const fingerprint = () =>
      digest(
        JSON.stringify([
          hub,
          readdirSync(root, { recursive: true, withFileTypes: true })
            .filter((x) => x.isFile())
            .map((x) => [x.name, digest(readFileSync(join(x.parentPath, x.name)))])
            .sort(),
        ]),
      )
    const before = fingerprint()
    const detail = await records(verificationId, attempt)
    const cli = fields(detail)
    const html = renderToStaticMarkup(<VerificationDetailView detail={detail} />)
    const summary = await query(verify, q)
    const impact = await query('devhub_impact', { ...q, file: 'backend/api/' + file })
    assert.equal(summary.planDigest, cli.planDigest)
    assert.equal(summary.verdict, 'failed')
    assert.equal(summary.freshness, cli.row.freshness)
    assert.equal(summary.firstFailure.id, live.firstFailure.id)
    assert.equal(summary.firstFailure.entryId, impact.items[0].entryId)
    assert.deepEqual(impact.items[0].priorityReasons, ['previous-failure'])
    assert.deepEqual(impact.evidenceGaps, cli.unknown)
    const errorId = summary.firstFailure.id
    const result = await query(diag, { ...q, errorId })
    assert.equal(summary.firstFailure.errorRef, cli.firstFailure.errorRef)
    assert.equal(fields(detail, 'diagnostics').failures.find((f) => f.key).assertion.actual, false)
    assert.equal(result.items[0].actual, false)
    assert.equal(result.items[0].expected, true)
    for (const value of [
      cli.planDigest,
      cli.firstFailure.errorRef,
      'previous-failure',
      'proof-graph',
      '实际 false',
      'current',
    ])
      assert.ok(html.includes(value), value)
    assert.ok(!JSON.stringify([html, summary, cli, impact, result]).includes(row.name))
    assert.equal((await query(diag, { ...q, attempt: 2, errorId })).error, 'unauthorized')
    assert.equal((await query(verify, { ...q, attempt: 3 })).error, 'no_data')
    assert.equal(
      (await query('devhub_impact', { ...q, file: '../private' })).error,
      'invalid_query',
    )
    // 临时目录无 Git 版本，两条真实读路径都必须保守标为 unknown。
    const http = await verificationRoutes(root).request('/verifications/' + verificationId + '/1')
    assert.equal(http.status, 200)
    const httpDetail = await http.json()
    const script = fileURLToPath(new URL('../../../scripts/testgraph/read.mjs', import.meta.url))
    const command = JSON.parse(
      execFileSync(process.execPath, [script, verificationId, '1', 'summary'], {
        cwd: root,
        encoding: 'utf8',
      }),
    )
    assert.deepEqual(command, fields(httpDetail))
    assert.equal(command.row.freshness, 'unknown')
    assert.equal(fingerprint(), before)
    current = { ...workspace, workspaceDigest: digest('drift') }
    assert.equal((await query(verify, q)).freshness, 'stale')
    hub = { state: 'offline' }
    assert.equal((await query(verify, q)).error, 'offline')
    assert.equal((await query(verify, { ...q, history: true })).freshness, 'stale')
    hub = { state: 'unauthorized' }
    assert.equal((await query(verify, { ...q, history: true })).error, 'unauthorized')
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})
