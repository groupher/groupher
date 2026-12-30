import assert from 'node:assert/strict'
import { test } from 'node:test'
import { mkdtempSync, mkdirSync, writeFileSync, readFileSync, rmSync, realpathSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { execFileSync } from 'node:child_process'
import { runMix, collect } from './daily.mjs'
import { checkMonitorBatch, monitorBinding } from './monitor-audit.mjs'
import { relations, domainModules } from './relations.mjs'

test('隔离最小 Mix 样本核对 Monitor 采集、联合 Resolver 归属、排除、漏项与原生失败', (t) => {
  const prior = process.env.TESTGRAPH_DOMAIN_AUDIT
  t.after(() => {
    if (prior === undefined) delete process.env.TESTGRAPH_DOMAIN_AUDIT
    else process.env.TESTGRAPH_DOMAIN_AUDIT = prior
  })
  const api = realpathSync(mkdtempSync(join(tmpdir(), 'tg-probe-')))
  t.after(() => rmSync(api, { recursive: true, force: true }))
  for (const sub of ['lib', 'test']) mkdirSync(join(api, sub))
  const put = (p, s) => writeFileSync(join(api, p), s)
  put(
    'mix.exs',
    'defmodule Probe.MixProject do\n use Mix.Project\n def project, do: [app: :probe, version: "1.0.0"]\nend\n',
  )
  put(
    'lib/probe.ex',
    `defmodule GroupherServer.Monitor.Findings.ApiQuery do
 def detect(a,b,c), do: candidate(a,b,c,1)
 def evidence(a,b,c), do: evidence_record(a,{b,c})
 defp candidate(a,b,c,d), do: {a,b,c,d}
 defp evidence_record(a,b), do: {a,b}
end
for mod <- [GroupherServerWeb.Resolvers.Widgets,GroupherServerWeb.Resolvers.AlertWall,GroupherServerWeb.Resolvers.Credentials,GroupherServer.Messaging.DeliveryWindow,GroupherServer.Messaging.DeliverySchedule,GroupherServer.Messaging.DeliveryAttempt,GroupherServer.CMS.Interactions.Projection.Query,GroupherServer.CMS.Interactions.Projection.AsyncRead,GroupherServer.CMS.Interactions.DefaultViewerState] do
 defmodule mod do
   def read(x), do: x
 end
end`,
  )
  put('test/test_helper.exs', 'ExUnit.start()')
  const file = 'test/probe_test.exs'
  put(
    file,
    `defmodule ProbeTest do
 use ExUnit.Case
 test "read" do
  assert {1,{2,3}} = GroupherServer.Monitor.Findings.ApiQuery.evidence(1,2,3)
  assert 1 = GroupherServerWeb.Resolvers.Widgets.read(1)
  assert 1 = GroupherServer.Messaging.DeliverySchedule.read(1)
  assert 1 = GroupherServer.CMS.Interactions.Projection.AsyncRead.read(1)
 end
 @tag :skip
 test "skipped", do: :ok
 @tag :deliberate
 test "failure", do: flunk("negative")
end`,
  )
  const tool = execFileSync('elixir', ['--version'], { encoding: 'utf8' })
  for (const kind of ['single', 'joint', 'all', 'joint-all', 'failed']) {
    const allDomains = kind.includes('all')
    if (allDomains) process.env.TESTGRAPH_DOMAIN_AUDIT = '1'
    else delete process.env.TESTGRAPH_DOMAIN_AUDIT
    const trace = kind.startsWith('joint') ? join(api, 'resolver-' + kind) : undefined
    const args = kind === 'failed' ? [] : ['--exclude', 'deliberate']
    const path = join(api, kind + '.jsonl')
    const audit = { allDomains, binding: monitorBinding({ kind }), path: path + '.monitor' }
    const exit = runMix({ api, path, args, files: [file], audit, trace })
    assert.equal(exit, kind === 'failed' ? 2 : 0)
    const rows = collect(path, exit, false, api)
    const data = JSON.parse(readFileSync(audit.path))
    const check = () => checkMonitorBatch(data, audit.binding, rows, api, !!trace, tool, allDomains)
    if (exit) {
      assert.throws(check)
      continue
    }
    const batch = check()
    assert.equal(batch.hits.length, 1)
    assert.equal(batch.excluded, 1)
    assert.equal(batch.skipped, 1)
    if (allDomains) {
      assert.deepEqual(Object.keys(batch.domains).sort(), Object.keys(domainModules).sort())
      assert.equal(batch.domains.messaging.asyncCalls, null)
      assert.equal(batch.domains.messaging.asyncCoverage, 'unknown')
      assert.equal(batch.domains.messaging.observedAsyncCalls, 0)
      assert.equal(batch.domains.messaging.hits.length, 1)
      assert.equal(batch.domains.interactions.hits.length, 1)
      assert.ok(batch.domains.messaging.hits[0].methods.every((m) => m.includes('.Messaging.')))
      assert.ok(
        batch.domains.interactions.hits[0].methods.every((m) => m.includes('.Interactions.')),
      )
      for (const field of ['unattributed', 'dropped']) {
        const invalid = structuredClone(data)
        invalid.report[field] = 1
        assert.throws(() =>
          checkMonitorBatch(invalid, audit.binding, rows, api, !!trace, tool, true),
        )
      }
      const missing = structuredClone(data)
      missing.report.installed = missing.report.installed.filter(
        (mfa) => !mfa.includes('DeliveryAttempt.'),
      )
      assert.throws(
        () => checkMonitorBatch(missing, audit.binding, rows, api, !!trace, tool, true),
        /domain-missing/,
      )
      const asynchronous = structuredClone(data)
      asynchronous.report.tests.find((row) => row.calls.length).calls[0].kind = 'child'
      assert.throws(() =>
        checkMonitorBatch(asynchronous, audit.binding, rows, api, !!trace, tool, true),
      )
    }
    assert.ok(batch.hits[0].methods.every((m) => m.includes('ApiQuery.')))
    if (trace)
      assert.ok(
        [...relations(data.report, rows, api, true, allDomains).values()]
          .flat()
          .every((m) => m.startsWith('GroupherServerWeb.Resolvers.')),
      )
    assert.throws(() => checkMonitorBatch(data, 'wrong', rows, api, !!trace, tool, allDomains))
    assert.throws(() => checkMonitorBatch(data, audit.binding, rows, api, !!trace, 'wrong'))
    data.report.ambiguous = 1
    assert.throws(check)
    data.report.ambiguous = 0
    data.report.tests.pop()
    assert.throws(check)
  }
})
