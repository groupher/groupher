import test from 'node:test'
import assert from 'node:assert/strict'
import { digest } from '../verification/plan.mjs'
import { key } from './archive.mjs'
import { reconcileShadow } from './reconcile-shadow.mjs'

function fixture() {
  const workspace = {
    baseCommit: 'base',
    candidateCommit: 'candidate',
    workspaceDigest: 'workspace',
  }
  const row = { file: 'test/a_test.exs', module: 'CaseA', name: 'test works', status: 'passed' }
  const id = key(row)
  const shadow = {
    runId: 'run',
    head: 'head',
    version: 'version',
    workspace,
    files: [row.file],
    requiredFiles: [row.file],
    directFiles: [],
    domains: Object.fromEntries(
      ['monitor', 'messaging', 'interactions'].map((d) => [
        d,
        { files: [row.file], rawFiles: [row.file] },
      ]),
    ),
    reasons: [],
    unknown: [],
    scanMs: 3,
    feedbackOnly: true,
    requiresFull: true,
  }
  const shadowDigest = digest(shadow)
  const planBody = { ...workspace, scope: 'full', producers: [{ items: [{ key: id }] }] }
  const plan = { ...planBody, planDigest: digest(planBody) }
  const hit = { id, file: row.file, methods: ['GroupherServer.Monitor.Findings.ApiQuery.detect/3'] }
  return {
    report: {
      runId: 'run',
      exit: 0,
      inventoryFiles: [row.file],
      nativeMode: 'full',
      binding: { head: 'head', version: 'version', workspace },
      native: { complete: true, rows: [row], files: [row.file], plannedMissingKeys: [] },
      timings: { scanMs: 4, maintenanceWallMs: 8, planningMs: 2, batchWallMs: 30, suiteRunMs: 20 },
    },
    shadow,
    shadowDigest,
    plan,
    audit: {
      complete: true,
      context: {
        id: 'run',
        version: 'version',
        head: 'head',
        commit: 'candidate',
        workspace: 'workspace',
        plan: plan.planDigest,
        shadowDigest,
        allDomains: true,
      },
      batches: [
        {
          label: 'batch-1',
          binding: 'checked-binding',
          identityDigest: digest([id]),
          reportDigest: 'checked-report',
          total: 1,
          setupUs: 100,
          finalizeUs: 200,
          hits: [hit],
          domains: {
            monitor: { hits: [hit] },
            messaging: { hits: [] },
            interactions: { hits: [] },
          },
        },
      ],
    },
    summary: {
      id: 'run',
      exit: 0,
      batches: [
        {
          label: 'batch-1',
          auditBinding: 'checked-binding',
          identityDigest: digest([id]),
          tests: 1,
        },
      ],
      planDigest: plan.planDigest,
      times: { shadow: 7, total: 50 },
    },
  }
}
test('完整同输入影子身份对账与成本分列，永不产生收益或授权', () => {
  const result = reconcileShadow(fixture())
  assert.equal(result.complete, true)
  assert.equal(result.timings.shadowWallMs, 7)
  assert.equal(result.timings.shadowScanMs, 3)
  assert.equal(result.timings.collectionSetupMs, 0.1)
  assert.equal(result.timings.collectionFinalizeMs, 0.2)
  assert.equal(result.savingsMs, null)
  assert.equal(result.extraOverheadMs, null)
  assert.equal(result.requiresFull, true)
})
for (const [name, mutate, expected] of [
  [
    '批次预期绑定',
    (x) => {
      x.summary.batches[0].auditBinding = 'other'
    },
    'batch-binding-or-identity-drift',
  ],
  [
    '批次身份',
    (x) => {
      x.audit.batches[0].identityDigest = 'other'
    },
    'batch-binding-or-identity-drift',
  ],
  [
    '顶层monitor命中漂移',
    (x) => {
      x.audit.batches[0].hits = []
    },
    'monitor-hits-drift',
  ],
  [
    '域方法错属',
    (x) => {
      x.audit.batches[0].domains.monitor.hits[0].methods = ['Other.Module.detect/3']
    },
    'invalid-hit:monitor',
  ],
  [
    '异步未归属记录',
    (x) => {
      x.audit.batches[0].domains.monitor.observedAsyncCalls = 1
    },
    'domain-incomplete:monitor',
  ],
  [
    '跨域并集掩盖本域漏选',
    (x) => {
      x.shadow.domains.monitor.files = []
      x.shadowDigest = digest(x.shadow)
      x.audit.context.shadowDigest = x.shadowDigest
    },
    'missed-domain:monitor',
  ],
  [
    '异步归属缺口',
    (x) => {
      x.audit.batches[0].domains.monitor.asyncCalls = 1
    },
    'domain-incomplete:monitor',
  ],
  [
    '重复summary批次',
    (x) => {
      x.summary.batches.push(x.summary.batches[0])
    },
    'invalid-evidence:batch-count-mismatch',
  ],
  ['事后篡改', (x) => x.shadow.files.push('test/b_test.exs'), 'shadow-digest-drift'],
  [
    '跨运行',
    (x) => {
      x.shadow.runId = 'other'
      x.shadowDigest = digest(x.shadow)
    },
    'run-binding-drift',
  ],
  [
    '过期环境',
    (x) => {
      x.report.binding.version = 'other'
    },
    'binding:version',
  ],
  [
    '完整计划丢身份',
    (x) => {
      x.plan.producers[0].items.push({ key: 'missing' })
    },
    'full-plan-identity-drift',
  ],
  [
    '原生被跳过却产生命中',
    (x) => {
      x.report.native.rows[0].status = 'skipped'
    },
    'invalid-hit:monitor',
  ],
  [
    '漏选正常通过命中',
    (x) => {
      x.shadow.files = []
      x.shadowDigest = digest(x.shadow)
      x.audit.context.shadowDigest = x.shadowDigest
    },
    'missed-dynamic:monitor',
  ],
  [
    '原生失败退出不一致',
    (x) => {
      x.report.native.rows[0].status = 'failed'
    },
    'native-status-exit-drift',
  ],
  [
    '缺三域',
    (x) => {
      delete x.audit.batches[0].domains.messaging
    },
    'missing-domain:messaging',
  ],
  [
    '未知归属',
    (x) => {
      x.audit.batches[0].domains.monitor.ambiguous = 1
    },
    'domain-incomplete:monitor',
  ],
  [
    '重复命中',
    (x) => {
      x.audit.batches[0].domains.monitor.hits.push(x.audit.batches[0].domains.monitor.hits[0])
    },
    'duplicate-hit:monitor',
  ],
  [
    '重复原生',
    (x) => {
      x.report.native.rows.push(x.report.native.rows[0])
    },
    'duplicate-native-identity',
  ],
  [
    '缺批次覆盖',
    (x) => {
      x.audit.batches[0].total = 0
    },
    'audit-native-count-drift',
  ],
  [
    '未知静态影响',
    (x) => {
      x.shadow.unknown.push('dynamic')
      x.shadowDigest = digest(x.shadow)
    },
    'shadow-unknown',
  ],
  [
    'stale只正向部分',
    (x) => {
      x.report.nativeMode = 'stale'
      x.plan = null
    },
    'stale-partial-not-full-control',
  ],
  [
    '审计布尔伪造',
    (x) => {
      x.audit.complete = 'true'
    },
    'audit-incomplete',
  ],
  [
    '缺采集计时',
    (x) => {
      delete x.audit.batches[0].setupUs
    },
    'probe-timing-missing',
  ],
])
  test(`负控：${name}`, () => {
    const x = fixture()
    mutate(x)
    const r = reconcileShadow(x)
    assert.equal(r.complete, false)
    assert.ok(r.issues.includes(expected), r.issues.join(','))
  })
test('破损输入返回不完整JSON，缺计时不补零', () => {
  const r = reconcileShadow({ report: null })
  assert.equal(r.complete, false)
  assert.equal(r.timings.collectionSetupMs, null)
  assert.equal(r.timings.totalWallMs, null)
  assert.doesNotThrow(() => JSON.stringify(r))
})

test('采集完整、本次预测匹配与长期授权独立', () => {
  const x = fixture(),
    r = reconcileShadow(x)
  assert.equal(r.states.collection.status, 'complete')
  assert.equal(r.states.prediction.status, 'matched-observed')
  assert.equal(r.states.prediction.contractsComplete, false)
  assert.equal(r.states.policy.status, 'blocked')
  assert.equal(r.states.policy.level, 'none')
})
test('静态unknown不否认完整采集，保留逐项原始原因并保持顶层严格', () => {
  const x = fixture()
  x.shadow.unknown = ['shared-helper', 'dynamic-receiver']
  x.shadowDigest = digest(x.shadow)
  x.audit.context.shadowDigest = x.shadowDigest
  const before = digest(x.shadow),
    r = reconcileShadow(x)
  assert.equal(r.complete, false)
  assert.equal(r.states.collection.status, 'complete')
  assert.equal(r.states.prediction.status, 'unknown')
  assert.ok(
    r.states.prediction.unknown.some(
      (item) => item.source === 'shadow.unknown' && item.reason === 'shared-helper',
    ),
  )
  assert.equal(digest(x.shadow), before)
})
test('采集与跨域掩盖漏选独立，其他域命中不能掩盖本域缺口', () => {
  const x = fixture()
  x.shadow.domains.monitor.files = []
  x.shadowDigest = digest(x.shadow)
  x.audit.context.shadowDigest = x.shadowDigest
  const r = reconcileShadow(x)
  assert.equal(r.states.collection.status, 'complete')
  assert.equal(r.states.prediction.status, 'mismatch')
  assert.ok(r.issues.includes('missed-domain:monitor'))
  assert.equal(r.states.policy.status, 'blocked')
})
test('跳过排除与真实故障记录完整不能解释成预测通过', () => {
  for (const status of ['skipped', 'excluded', 'failed']) {
    const x = fixture()
    x.report.native.rows[0].status = status
    x.audit.batches[0].hits = []
    x.audit.batches[0].domains.monitor.hits = []
    if (status === 'failed') {
      x.summary.exit = 2
      x.report.exit = 2
    }
    const r = reconcileShadow(x)
    assert.equal(r.states.collection.status, 'complete')
    assert.equal(r.states.prediction.status, 'unknown')
    assert.equal(r.complete, false)
    assert.ok(
      r.states.prediction.unknown.some(
        (item) => item.source === 'native.rows' && item.reason === status + ':1',
      ),
    )
    assert.equal(r.states.policy.status, 'blocked')
  }
})
test('缺失域、歧义与破损输入不能冒充采集完整', () => {
  for (const mutate of [
    (x) => {
      delete x.audit.batches[0].domains.messaging
    },
    (x) => {
      x.audit.batches[0].domains.monitor.ambiguous = 1
    },
  ]) {
    const x = fixture()
    mutate(x)
    const r = reconcileShadow(x)
    assert.equal(r.states.collection.status, 'incomplete')
    assert.equal(r.states.policy.status, 'blocked')
  }
  const r = reconcileShadow({})
  assert.equal(r.states.collection.status, 'unavailable')
  assert.equal(r.states.prediction.status, 'unavailable')
  assert.equal(r.states.policy.status, 'blocked')
})

test('真实unknown组合逐项解释当轮观测与长期合同，不永久混为unknown', () => {
  const x = fixture()
  x.shadow.unknown = [
    'monitor:runtime-dispatch-unobserved',
    'monitor:contract-completeness-unproven',
  ]
  x.shadowDigest = digest(x.shadow)
  x.audit.context.shadowDigest = x.shadowDigest
  const before = digest(x.shadow),
    r = reconcileShadow(x)
  assert.equal(r.complete, false)
  assert.equal(r.states.collection.status, 'complete')
  assert.equal(r.states.prediction.status, 'matched-observed')
  const dispositions = r.states.prediction.unknown
  assert.equal(
    dispositions.find((item) => item.reason === x.shadow.unknown[0]).disposition,
    'observed-this-run',
  )
  assert.equal(
    dispositions.find((item) => item.reason === x.shadow.unknown[1]).disposition,
    'unproven-contract',
  )
  assert.deepEqual(r.states.prediction.observedScope.coveredDomains, ['monitor'])
  assert.ok(r.states.prediction.observedScope.uncoveredDomains.includes('messaging'))
  assert.equal(r.states.policy.status, 'blocked')
  assert.equal(digest(x.shadow), before)
})
test('无域命中、跳过或缺失时不能通过其他域证据解除runtime未知', () => {
  for (const mode of ['uncovered', 'skipped', 'missing']) {
    const x = fixture()
    x.shadow.unknown = [
      mode === 'uncovered'
        ? 'messaging:runtime-dispatch-unobserved'
        : 'monitor:runtime-dispatch-unobserved',
      'monitor:contract-completeness-unproven',
    ]
    if (mode === 'skipped') {
      x.report.native.rows[0].status = 'skipped'
      x.audit.batches[0].hits = []
      x.audit.batches[0].domains.monitor.hits = []
    }
    if (mode === 'missing') delete x.audit.batches[0].domains.monitor
    x.shadowDigest = digest(x.shadow)
    x.audit.context.shadowDigest = x.shadowDigest
    const r = reconcileShadow(x)
    assert.notEqual(r.states.prediction.status, 'matched-observed')
    assert.equal(r.states.policy.status, 'blocked')
    assert.ok(
      r.states.prediction.unknown.some(
        (item) =>
          item.reason.endsWith('runtime-dispatch-unobserved') && item.disposition === 'unresolved',
      ),
    )
  }
})

test('正常 stale 不要求额外探针，不把未执行部分当成采集漂移', () => {
  const x = fixture()
  x.report.nativeMode = 'stale'
  x.plan = null
  x.audit = undefined
  const r = reconcileShadow(x)
  assert.equal(r.states.collection.status, 'partial')
  assert.equal(r.states.prediction.status, 'unknown')
  assert.equal(r.states.policy.status, 'blocked')
  assert.equal(r.timings.collectionSetupMs, null)
  assert.deepEqual(r.issues, ['stale-partial-not-full-control'])
  assert.equal(r.complete, false)
})
