import assert from 'node:assert/strict'
import test from 'node:test'

import { budgetId, evaluateBudget, policyChanges, validatePolicy } from './gate.mjs'
import { digest } from './select.mjs'
import {
  browserMarkdown,
  creditBrowser,
  markdown,
  reconcileBrowser,
  summarize,
} from './summary.mjs'

const template = {
  check: 'sql',
  key: 'comment.page/author-scaling',
  mode: 'strict',
  comparison: 'absolute',
  metric: 'queries',
  dimensions: { size: 50 },
  limit: 10,
  triggers: ['frontend/core'],
  owner: 'CMS',
  source: '测试夹具',
}
const date = '2026-12-17'
const policy = (rules = [template], exceptions = []) => ({ budgets: rules, exceptions })
const sample = (value, size = 50, extra = {}) => ({
  key: template.key,
  status: 'collected',
  dimensions: { size },
  metrics: { queries: value },
  ...extra,
})
const report = (...samples) => ({ samples, toolchain: { node: 'test' }, measurement: 'metric-1' })
const evaluate = (candidate, baseline, options = {}, exceptions = []) =>
  evaluateBudget({ ...template, ...options }, candidate, baseline, exceptions, date)

test('绝对预算区分五种状态', () => {
  const expected = [
    [9, 10, 'within-budget'],
    [9, 11, 'new-regression'],
    [12, 12, 'existing-over-budget'],
    [13, 12, 'improved-but-over-budget'],
    [13, 15, 'worsened-over-budget'],
  ]
  for (const [before, after, status] of expected) {
    assert.equal(evaluate(report(sample(after)), report(sample(before))).status, status)
  }
})

test('规模增长、同规模增量、零基准和不同配置独立核对', () => {
  const scaling = { comparison: 'scaling', from: { size: 10 }, limit: 0 }
  assert.equal(evaluate(report(sample(50), sample(10, 10)), undefined, scaling).delta, 40)
  assert.equal(evaluate(report(sample(10, 10)), undefined, scaling).status, 'missing')
  assert.equal(evaluate(report(sample(50)), undefined, scaling).status, 'incomparable')
  const delta = { comparison: 'delta', limit: 2 }
  const result = evaluate(report(sample(3)), report(sample(0)), delta)
  assert.equal(result.status, 'new-regression')
  assert.equal(result.percent, null)
  assert.equal(evaluate(report(sample(5)), report(sample(5, 10)), delta).status, 'incomparable')
  const production = report(sample(3, 50, { comparison: { plugins: ['cloudflare'] } }))
  const development = report(sample(3, 50, { comparison: { plugins: [] } }))
  assert.equal(evaluate(production, development).reason, 'measurement-mismatch')
})

test('例外仅覆盖指定数值，采集失败、重复、不可比及到期均保留失败', () => {
  const exception = {
    budget: budgetId(template),
    expires: date,
    maximum: 12,
    reason: '一次变更',
    owner: 'CMS',
  }
  const approved = [exception]
  assert.equal(evaluate(report(sample(12)), report(sample(10)), {}, approved).status, 'excepted')
  assert.equal(
    evaluate(report(sample(13)), report(sample(10)), {}, approved).status,
    'new-regression',
  )
  assert.equal(
    evaluate(report(sample(12)), report(sample(10)), {}, [{ ...exception, expires: '2026-12-16' }])
      .status,
    'new-regression',
  )
  assert.equal(evaluate(report(sample(12)), undefined, {}, approved).status, 'incomparable')
  assert.equal(
    evaluate(
      report(sample(12, 50, { status: 'collection-failed' })),
      report(sample(10)),
      {},
      approved,
    ).status,
    'collection-failed',
  )
  assert.equal(
    evaluate(report(sample(12), sample(12)), report(sample(10))).status,
    'configuration-error',
  )
  assert.throws(() => validatePolicy(policy([template, template])), /预算配置错误/)
  assert.throws(
    () => validatePolicy(policy([template], [{ ...exception, expires: '2026-02-30' }])),
    /预算例外配置错误/,
  )
})

test('降级、删除触发、提高预算和移除样本维度按基准策略检出', () => {
  for (const change of [
    { mode: 'report' },
    { dimensions: { size: 10 } },
    { limit: 11 },
    { triggers: ['other'] },
  ]) {
    assert.ok(
      policyChanges(policy(), policy([{ ...template, ...change }]), true).some(
        ({ blocking }) => blocking,
      ),
    )
  }

  const candidate = {
    version: 1,
    baseline: 'base',
    candidate: 'head',
    files: ['frontend/core/query/comment.ts'],
    scenarios: {},
    selected: {},
  }
  const plan = { ...candidate, id: digest(candidate) }
  const result = summarize({
    plan,
    reports: [],
    approved: policy(),
    proposed: policy([]),
    identity: { run: 'local' },
    date,
  })
  assert.equal(result.blocking, true)
  assert.match(result.errors[0], /候选计划未选择/)
})

test('已选无结果、产物混用和普通 Report Only 状态', () => {
  const payload = {
    version: 1,
    baseline: 'base',
    candidate: 'head',
    files: [],
    scenarios: {},
    selected: { sql: { [template.key]: { owners: ['comment.page'] } } },
  }
  const plan = { ...payload, id: digest(payload) }
  const approved = policy([{ ...template, mode: 'report' }])
  const args = {
    plan,
    approved,
    proposed: approved,
    identity: { run: 'local', attempt: '2' },
    date,
  }
  const missing = summarize({ ...args, reports: [] })
  assert.equal(missing.byCheck.sql.units[0].status, 'missing')
  assert.equal(missing.blocking, false)
  const samples = [sample(11)]
  const artifact = {
    ...report(...samples),
    version: 1,
    side: 'candidate',
    check: 'sql',
    plan: plan.id,
    commit: 'head',
    run: 'local',
    attempt: '1',
    artifact: digest(samples),
  }
  assert.equal(summarize({ ...args, reports: [artifact] }).blocking, true)
  const matching = summarize({ ...args, reports: [{ ...artifact, attempt: '2', status: 1 }] })
  assert.equal(matching.byCheck.sql.units[0].status, 'execution-failed')
})

test('严格预算独立处理执行失败和伪造的采集状态', () => {
  const payload = {
    version: 1,
    baseline: 'base',
    candidate: 'head',
    files: [],
    scenarios: {},
    selected: { sql: { [template.key]: { owners: ['comment.page'] } } },
  }
  const plan = { ...payload, id: digest(payload) }
  const artifact = (side, samples, status = 0) => ({
    ...report(...samples),
    side,
    version: 1,
    status,
    check: 'sql',
    plan: plan.id,
    commit: plan[side],
    run: 'local',
    artifact: digest(samples),
  })
  const candidate = artifact('candidate', [sample(10), sample(10, 10)])
  const baseline = artifact('baseline', [sample(10)])
  const run = (current, reference, rules = policy()) =>
    summarize({
      plan,
      reports: [current, reference],
      approved: rules,
      proposed: rules,
      identity: { run: 'local' },
      date,
    })

  const candidateFailed = run({ ...candidate, status: 1 }, baseline)
  assert.equal(candidateFailed.blocking, true)
  assert.equal(candidateFailed.byCheck.sql.approved[0].status, 'execution-failed')

  const baselineFailed = run(candidate, { ...baseline, status: 1 })
  assert.equal(baselineFailed.blocking, true)
  assert.equal(baselineFailed.byCheck.sql.approved[0].reason, 'reference-execution-failed')

  const scaling = { ...template, comparison: 'scaling', from: { size: 10 }, limit: 0 }
  const sameCommit = run(candidate, { ...baseline, status: 1 }, policy([scaling]))
  assert.equal(sameCommit.blocking, false)
  assert.equal(sameCommit.byCheck.sql.approved[0].status, 'within-budget')

  for (const status of ['within-budget', 'excepted']) {
    const invalid = artifact('candidate', [sample(10, 50, { status, metrics: {} })])
    const result = run(invalid, baseline)
    assert.equal(result.blocking, true)
    assert.equal(result.byCheck.sql.approved[0].status, 'configuration-error')
  }

  assert.equal(run(artifact('candidate', [null]), baseline).blocking, true)
  assert.equal(run({ ...candidate, samples: undefined }, baseline).blocking, true)
})

test('没有预算也报告实测，重复基线和失败产物不产生增量', () => {
  const payload = {
    version: 1,
    baseline: 'base',
    candidate: 'head',
    files: [],
    scenarios: {},
    selected: { sql: { [template.key]: { owners: ['comment.page'] } } },
  }
  const plan = { ...payload, id: digest(payload) }
  const artifact = (side, samples, extra = {}) => ({
    ...report(...samples),
    side,
    version: 1,
    check: 'sql',
    plan: plan.id,
    commit: plan[side],
    run: 'local',
    artifact: digest(samples),
    ...extra,
  })
  const measured = (queries) =>
    sample(queries, 50, { metrics: { queries, 'response-kb': queries * 1.25 } })
  const candidate = artifact('candidate', [measured(12)])
  const run = (baseline, current = candidate, outcome) =>
    summarize({
      plan,
      reports: [current, ...(baseline ? [baseline] : [])],
      approved: policy([]),
      proposed: policy([]),
      identity: { run: 'local' },
      baselineOutcomes: { sql: outcome },
      date,
    })
  const baseline = artifact('baseline', [measured(10)])
  const compared = run(baseline)
  assert.equal(compared.byCheck.sql.comparisons[0].metrics.queries.delta, 2)
  assert.match(markdown(compared), /12.5 KB \| 15 KB \| 2.5 KB \| compared/)
  assert.match(markdown(run()), /15 KB \| — \| reference-missing/)
  const duplicate = run(artifact('baseline', [measured(10), measured(11)]))
  assert.equal(duplicate.blocking, false)
  assert.equal(duplicate.byCheck.sql.comparisons[0].reason, 'reference-duplicate')
  assert.equal(run({ ...baseline, status: 1 }).byCheck.sql.comparisons[0].reason, 'baseline-failed')
  assert.equal(run(undefined, candidate, 'skipped').byCheck.sql.baselineStatus, 'reference-missing')
  for (const outcome of ['failure', 'cancelled', 'success']) {
    const failed = run(undefined, candidate, outcome)
    const sql = failed.byCheck.sql
    assert.equal(failed.blocking, false)
    assert.equal(sql.status, 'collected')
    assert.equal(sql.baselineStatus, 'baseline-failed')
    assert.equal(sql.comparisons[0].reason, 'baseline-failed')
    assert.equal(sql.comparisons[0].metrics.queries, 12)
    assert.match(markdown(failed), /15 KB \| — \| baseline-failed/)
  }
  assert.equal(
    run(baseline, candidate, 'failure').byCheck.sql.comparisons[0].reason,
    'baseline-failed',
  )
  const repeated = run(baseline, artifact('candidate', [measured(12), measured(13)]))
  assert.equal(repeated.blocking, true)
  assert.ok(
    repeated.byCheck.sql.comparisons.every(({ reason }) => reason === 'candidate-duplicate'),
  )
})

test('可比报告输出字段、SQL 指纹及新增 Bundle 依赖路径的归因', () => {
  const bundleKey = 'community.post.detail'
  const payload = {
    version: 1,
    baseline: 'base',
    candidate: 'head',
    files: [],
    scenarios: {},
    selected: { sql: { [template.key]: {} }, bundle: { [bundleKey]: {} } },
  }
  const plan = { ...payload, id: digest(payload) }
  const artifact = (check, side, entry) => ({
    ...report(entry),
    version: 1,
    check,
    side,
    plan: plan.id,
    run: 'local',
    commit: plan[side],
    artifact: digest([entry]),
  })
  const fp = 'profile-query-digest'
  const oldSQL = sample(10, 50, {
    fields: ['entries.id'],
    fingerprints: [
      { source: 'users', fingerprint: fp, count: 1 },
      { source: 'comments', fingerprint: 'old-digest', count: 2 },
    ],
  })
  const newSQL = sample(11, 50, {
    fields: ['entries.author'],
    fingerprints: [{ source: 'users', fingerprint: fp, count: 4 }],
  })
  const initial = {
    key: bundleKey,
    status: 'collected',
    dimensions: {},
    metrics: { 'client-js-gzip-kb': 2 },
  }
  const oldBundle = { ...initial, modules: ['root.tsx'] }
  const newBundle = {
    ...initial,
    modules: ['root.tsx', 'npm:editor'],
    dependencies: { editor: [['root.tsx', 'npm:editor']] },
  }
  const reports = [
    artifact('sql', 'baseline', oldSQL),
    artifact('sql', 'candidate', newSQL),
    artifact('bundle', 'baseline', oldBundle),
    artifact('bundle', 'candidate', newBundle),
  ]
  const summary = summarize({
    plan,
    reports,
    approved: policy([]),
    proposed: policy([]),
    identity: { run: 'local' },
    date,
  })
  const sql = summary.byCheck.sql.comparisons[0]
  assert.deepEqual(sql.fieldsAdded, ['entries.author'])
  assert.deepEqual(sql.fieldsRemoved, ['entries.id'])
  assert.deepEqual(
    sql.fingerprintChanges.map(({ source, delta }) => [source, delta]),
    [
      ['users', 3],
      ['comments', -2],
    ],
  )
  assert.deepEqual(summary.byCheck.bundle.comparisons[0].addedPaths, [
    { group: 'editor', paths: [['root.tsx', 'npm:editor']] },
  ])
  assert.match(markdown(summary), /users 指纹 `profile-query-digest` · 1 → 4 次/)
  assert.match(markdown(summary), /root.tsx → npm:editor/)
})

test('浏览器步骤依赖本次尝试，前置失败不借用上次证据', () => {
  const key = 'list-vote'
  const ids = ['post.upvote', 'post.undo-upvote']
  const plan = {
    scenarios: Object.fromEntries(ids.map((id) => [id, { e2e: [key] }])),
    selected: { e2e: { [key]: { owners: ids, requiredSteps: ids } } },
  }
  const runs = [
    {
      key,
      attempt: 0,
      status: 'failed',
      requiredSteps: ids,
      steps: [
        { id: ids[0], status: 'passed' },
        { id: ids[1], status: 'failed' },
      ],
      evidence: { [ids[0]]: { polls: 2, operations: ['UpvotePost'] } },
    },
    { key, attempt: 1, status: 'failed', requiredSteps: ids, steps: [] },
  ]
  assert.deepEqual(
    creditBrowser(plan, runs.slice(0, 1)).map(({ status }) => status),
    ['passed', 'failed'],
  )
  assert.deepEqual(
    creditBrowser(plan, runs).map(({ status }) => status),
    ['not-executed', 'not-executed'],
  )
})

test('浏览器 SSR 证据区分 Hydration 通过和页面 SQL 采集完整', () => {
  const key = 'post-ssr'
  const plan = { scenarios: { 'post.detail': { ssr: [key] } } }
  const report = (observations) => [
    { key, attempt: 0, status: 'passed', evidence: { 'ssr.post.detail': { observations } } },
  ]
  assert.equal(creditBrowser(plan, report([]))[0].status, 'collection-failed')
  const observations = [
    { cache: 'cold-browser', pageSql: { status: 'not-collected', count: 42 } },
    { cache: 'warm-browser', pageSql: { status: 'collected', count: 27 } },
  ]
  const [result] = creditBrowser(plan, report(observations))
  assert.equal(result.status, 'passed')
  assert.deepEqual(result.pageSql, [
    { cache: 'cold-browser', status: 'not-collected' },
    { cache: 'warm-browser', status: 'collected', sqlCount: 27 },
  ])
})

test('SSR 订阅者和不可用资源需要各自的冷启动证据', () => {
  const subscriber = 'community.post.detail.ssr.subscriber'
  const unavailable = 'community.post.detail.ssr.unavailable'
  const plan = { scenarios: { 'post.detail': { ssr: [subscriber, unavailable] } } }
  const make = (key, observations) => [
    { key, attempt: 0, status: 'passed', evidence: { 'ssr.post.detail': { observations } } },
  ]
  const cold = { cache: 'cold-browser', pageSql: { status: 'not-collected' } }
  const guest = { ...cold, identity: 'guest', outcome: 'readable' }
  const member = { ...guest, identity: 'subscriber' }
  const deleted = { ...guest, outcome: 'deleted', responseStatus: 200 }
  const missing = { ...guest, outcome: 'missing', responseStatus: 404 }

  const incomplete = creditBrowser(plan, [
    ...make(subscriber, [guest]),
    ...make(unavailable, [deleted]),
  ])
  assert.deepEqual(
    incomplete.map(({ status }) => status),
    ['collection-failed', 'collection-failed'],
  )
  const results = creditBrowser(plan, [
    ...make(subscriber, [member]),
    ...make(unavailable, [deleted, missing]),
  ])
  assert.deepEqual(
    results.map(({ status }) => status),
    ['passed', 'passed'],
  )
  assert.deepEqual(
    results[1].pageSql.map(({ outcome, responseStatus, sqlCount }) => [
      outcome,
      responseStatus,
      sqlCount,
    ]),
    [
      ['deleted', 200, undefined],
      ['missing', 404, undefined],
    ],
  )
  const md = browserMarkdown({ results, misses: [], missing: [] })
  assert.match(md, /cold-browser\/subscriber\/readable · 页面 SQL not-collected/)
  assert.match(md, /cold-browser\/guest\/missing\/404 · 页面 SQL not-collected/)
})

test('已选浏览器跳过、缺步骤或原生失败时不能通过核销', () => {
  const plan = {
    scenarios: { 'post.upvote': { e2e: ['vote'] } },
    selected: { e2e: { vote: { owners: ['post.upvote'], requiredSteps: ['post.upvote'] } } },
  }
  const requiredSteps = ['post.upvote']
  const evidence = { 'post.upvote': { polls: 1 } }
  const attempt = (status, steps = []) => ({
    key: 'vote',
    attempt: 0,
    status,
    steps,
    requiredSteps,
    evidence,
  })
  const step = { id: 'post.upvote', status: 'passed' }
  for (const row of [
    attempt('passed'),
    { ...attempt('passed'), requiredSteps: [], evidence: {} },
    { ...attempt('passed', [step]), evidence: {} },
  ]) {
    const result = reconcileBrowser(plan, { samples: [row] })
    assert.equal(result.missing.length, 1)
    assert.deepEqual(result.errors, [])
  }
  for (const row of [attempt('skipped'), attempt('failed', [step])]) {
    assert.equal(reconcileBrowser(plan, { samples: [row] }).nativeFailures.length, 1)
  }
  assert.deepEqual(reconcileBrowser(plan, { samples: [attempt('passed', [step])] }).missing, [])
})

test('只用未选中用例的最终尝试判定漏选，独立记录重试恢复', () => {
  const plan = { scenarios: {}, selected: {} }
  const samples = [
    { key: 'recovered', attempt: 1, status: 'passed' },
    { key: 'timeout', attempt: 2, status: 'timedOut' },
    { key: 'interrupted', attempt: 1, status: 'interrupted' },
    { key: 'recovered', attempt: 0, status: 'failed' },
    { key: 'timeout', attempt: 1, status: 'failed' },
  ]
  const result = reconcileBrowser(plan, { mode: 'full', samples })
  assert.deepEqual(
    result.misses.map(({ key }) => key),
    ['timeout', 'interrupted'],
  )
  assert.deepEqual(
    result.recovered.map(({ key }) => key),
    ['recovered'],
  )
})

test('Report Only 也需要 SQL 固定样本集完整，且列出缺失与额外维度', () => {
  const payload = {
    version: 1,
    baseline: 'base',
    candidate: 'head',
    revision: 'working-revision',
    files: [],
    scenarios: {},
    selected: { sql: { [template.key]: { expectedSamples: [{ size: 10 }, { size: 50 }] } } },
  }
  const plan = { ...payload, id: digest(payload) }
  const run = (...samples) =>
    summarize({
      plan,
      reports: [
        {
          ...report(...samples),
          version: 1,
          side: 'candidate',
          check: 'sql',
          plan: plan.id,
          commit: 'head',
          run: 'local',
          artifact: digest(samples),
        },
      ],
      approved: policy([]),
      proposed: policy([]),
      identity: { run: 'local' },
      date,
    })
  const incomplete = run(sample(3), sample(1, 5))
  assert.equal(incomplete.blocking, true)
  assert.equal(incomplete.byCheck.sql.status, 'incomplete')
  assert.deepEqual(incomplete.byCheck.sql.units[0].missingSamples, [{ size: 10 }])
  assert.deepEqual(incomplete.byCheck.sql.units[0].unexpectedSamples, [{ size: 5 }])
  const complete = run(sample(1, 10), sample(3))
  assert.equal(complete.blocking, false)
  assert.equal(complete.byCheck.sql.status, 'collected')
  assert.match(markdown(complete), /候选内容摘要 .*working-revision/)
})

test('浏览器逐个核销已选键并拒绝计划中的双向归属不一致', () => {
  const plan = {
    selected: { e2e: { orphan: { owners: ['post.detail'] } }, ssr: {} },
    scenarios: { 'comment.page': { ssr: ['unselected'] } },
  }
  const result = reconcileBrowser(plan, { status: 0, samples: [] })
  assert.deepEqual(result.nativeFailures, [{ key: 'orphan', status: 'missing' }])
  assert.deepEqual(result.errors, [
    '浏览器计划归属不匹配 e2e/orphan',
    '浏览器计划归属不匹配 ssr/unselected',
  ])
})

test('目标分支已批准的浏览器步骤不可从候选计划与清单同时删去', () => {
  const plan = {
    selected: { e2e: { vote: { owners: ['post.upvote'] } } },
    scenarios: { 'post.upvote': { e2e: ['vote'] } },
  }
  const report = { samples: [{ key: 'vote', status: 'passed', attempt: 0, requiredSteps: [] }] }
  const result = reconcileBrowser(plan, report, {
    declared: {},
    approved: { vote: ['post.upvote'] },
  })
  assert.deepEqual(result.errors, ['必需浏览器步骤与计划或已批准清单不一致 e2e/vote'])
})
