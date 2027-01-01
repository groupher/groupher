import assert from 'node:assert/strict'
import { execFileSync, spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import {
  copyFileSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  readdirSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import test from 'node:test'

import { incrementalSqlKeys, sqlCacheProjection, sqlShadow } from './sql-ci.mjs'
import { summarize } from './summary.mjs'

const digest = (value) => createHash('sha256').update(JSON.stringify(value)).digest('hex')
const source = 'backend/api/test/performance/ticket_test.exs'
const plan = {
  id: 'plan',
  baseline: 'base',
  candidate: 'head',
  files: [source],
  selected: {
    sql: {
      ticket: { source, expectedSamples: [{ size: 1 }] },
      post: {
        source: 'backend/api/test/performance/post_test.exs',
        expectedSamples: [{ size: 1 }],
      },
    },
  },
}
const samples = ['ticket', 'post'].map((key) => ({
  key,
  dimensions: { size: 1 },
  status: 'collected',
  caseDefinition: key,
  metrics: { 'sql-count': 3, 'duration-ms': 20 },
}))
const report = (side, rows = samples, extra = {}) => ({
  version: 1,
  check: 'sql',
  side,
  plan: 'plan',
  commit: plan[side],
  revision: plan[side],
  measurement: 'v1',
  toolchain: { beam: 'v1' },
  status: 0,
  samples: rows,
  artifact: digest(rows),
  ...extra,
})
const cache = (raw) => sqlCacheProjection({ ...raw, side: 'candidate' })

test('缓存逐样本对照fresh，耗时漂移不当作确定性漂移，查询数变化被检出', () => {
  const baseline = report('baseline')
  const duration = samples.map((sample) => ({
    ...sample,
    metrics: { ...sample.metrics, 'duration-ms': 999 },
  }))
  const hit = sqlShadow(plan, baseline, report('candidate'), cache(report('baseline', duration)))
  assert.equal(hit.cache.availableSamples, 2)
  assert.equal(hit.cache.driftSamples, 0)
  assert.equal(hit.cache.savedSeconds, 0)
  assert.equal(hit.cache.potentialSavedSeconds, null)
  const drift = duration.map((sample) => ({
    ...sample,
    metrics: { ...sample.metrics, 'sql-count': 4 },
  }))
  assert.equal(
    sqlShadow(plan, baseline, report('candidate'), cache(report('baseline', drift))).cache
      .driftSamples,
    2,
  )
})

test('事务数与作者查询增长各自触发漂移，旧指纹缓存失效，计时变化仍忽略', () => {
  const baseline = report('baseline')
  const previous = cache(baseline)
  const old = sqlShadow(plan, baseline, report('candidate'), { ...previous, version: 1 })
  assert.equal(old.cacheValid, false)
  for (const metric of ['transactions', 'author-query-growth']) {
    const changed = samples.map((sample) => ({
      ...sample,
      metrics: { ...sample.metrics, [metric]: 1 },
    }))
    const fresh = report('baseline', changed)
    const result = sqlShadow(plan, fresh, report('candidate'), previous)
    assert.equal(result.cache.driftSamples, 2)
    assert.equal(result.incremental.confusion.falseNegative, 1)
    assert.equal(result.incremental.confusion.truePositive, 1)
    const timed = changed.map((sample) => ({
      ...sample,
      metrics: { ...sample.metrics, 'query-us': 10, 'decode-us': 20, 'queue-us': 30 },
    }))
    const same = sqlShadow(plan, fresh, report('candidate', timed), cache(fresh))
    assert.equal(same.rows[0].observedChange, false)
  }
})

test('跨版本、失败、摘要错误、缺样本和工具链漂移不构成缓存命中', () => {
  for (const raw of [
    report('baseline', samples, { commit: 'other' }),
    report('baseline', samples, { status: 1 }),
    report('baseline', samples, { artifact: 'bad' }),
    report('baseline', samples.slice(1)),
    report('baseline', samples, { toolchain: { beam: 'other' } }),
  ]) {
    assert.equal(
      sqlShadow(plan, report('baseline'), report('candidate'), cache(raw)).cacheValid,
      false,
    )
  }
  const missing = sqlShadow(plan, null, report('candidate'), null)
  assert.equal(missing.incremental.confusion, null)
})

test('局部原生测试变更作保守预测，未知路径全选；全量对照发现遗漏的变化', () => {
  assert.deepEqual(incrementalSqlKeys(plan).keys, ['ticket'])
  assert.deepEqual(incrementalSqlKeys({ ...plan, files: ['backend/api/lib/tickets.ex'] }).keys, [
    'ticket',
    'post',
  ])
  const changed = samples.map((sample) =>
    sample.key === 'post' ? { ...sample, metrics: { 'sql-count': 4 } } : sample,
  )
  const result = sqlShadow(plan, report('baseline'), report('candidate', changed), null)
  assert.equal(result.incremental.confusion.falseNegative, 1)
  assert.equal(result.incremental.confusion.falsePositive, 1)
})

test('阶段收据保留命令失败退出码，正式失败不会被观测器吞掉', () => {
  const directory = mkdtempSync(join(tmpdir(), 'sql-ci-'))
  try {
    const receipt = join(directory, 'timing.ndjson')
    const result = spawnSync(process.execPath, [
      'scripts/scenarios/sql-ci.mjs',
      'phase',
      receipt,
      'failed',
      '.',
      process.execPath,
      '-e',
      'process.exit(7)',
    ])
    assert.equal(result.status, 7)
    const row = JSON.parse(readFileSync(receipt, 'utf8'))
    assert.equal(row.status, 7)
    assert.ok(row.elapsedMs >= 0)
    assert.ok(row.started <= row.ended)
  } finally {
    rmSync(directory, { recursive: true })
  }
})

test('缓存发布使用candidate真实SHA且不包含样本变量或文档', () => {
  const projection = sqlCacheProjection(
    report(
      'candidate',
      samples.map((sample) => ({
        ...sample,
        variables: { secret: 'private-value' },
        document: 'private-document',
      })),
    ),
  )
  assert.equal(projection.context.commit, 'head')
  assert.equal(projection.context.side, 'candidate')
  assert.ok(!JSON.stringify(projection).includes('private-'))
  const incompatible = sqlShadow(
    plan,
    report('baseline'),
    report('candidate', samples, {
      measurement: 'changed',
    }),
    null,
  )
  assert.equal(incompatible.incremental.incomparableSamples, 2)
  assert.deepEqual(incompatible.incremental.confusion, {
    truePositive: 0,
    falsePositive: 0,
    falseNegative: 0,
    trueNegative: 0,
  })
})

test('额外、重复或空样本不进入全量对照，不会解引用缺失candidate', () => {
  for (const rows of [
    [...samples, samples[0]],
    [...samples, { ...samples[0], key: 'unknown' }],
    [...samples, null],
  ]) {
    const result = sqlShadow(plan, report('baseline', rows), report('candidate'), null)
    assert.equal(result.baselineValid, false)
    assert.equal(result.incremental.confusion, null)
    assert.deepEqual(result.rows, [])
  }
})

test('冷与热缓存证据不污染两侧checkout，根目录未跟踪产物仍被正式检查拒绝', () => {
  const directory = mkdtempSync(join(tmpdir(), 'sql-ci-clean-'))
  const script = resolve('scripts/scenarios/sql-ci.mjs')
  const git = (cwd, ...args) => execFileSync('git', args, { cwd, stdio: 'pipe' })
  const prepare = (checkout) => {
    mkdirSync(join(checkout, 'scripts/scenarios'), { recursive: true })
    copyFileSync('.gitignore', join(checkout, '.gitignore'))
    for (const file of [
      'select.mjs',
      'registry.mjs',
      'validate.mjs',
      'system.mjs',
      'seed-run.ts',
    ]) {
      copyFileSync('scripts/scenarios/' + file, join(checkout, 'scripts/scenarios', file))
    }
    // 仅满足未使用的浏览器 CLI 模块解析；干净校验使用真实 select.mjs。
    const playwright = join(checkout, 'node_modules/@playwright/test')
    mkdirSync(playwright, { recursive: true })
    writeFileSync(
      join(playwright, 'package.json'),
      JSON.stringify({ name: '@playwright/test', exports: { './cli': './cli.js' } }),
    )
    writeFileSync(join(playwright, 'cli.js'), '')
    git(checkout, 'init', '--quiet')
    git(checkout, 'add', '.')
    git(
      checkout,
      '-c',
      'user.name=fixture',
      '-c',
      'user.email=fixture@example.test',
      '-c',
      'core.hooksPath=/dev/null',
      'commit',
      '--quiet',
      '--no-gpg-sign',
      '-m',
      'fixture',
    )
  }
  const clean = (checkout) =>
    spawnSync(
      process.execPath,
      [
        '--eval',
        "import { assertCleanWorkspace } from './scripts/scenarios/select.mjs'; assertCleanWorkspace()",
      ],
      { cwd: checkout, encoding: 'utf8' },
    )
  try {
    const candidate = join(directory, 'candidate')
    const baseline = join(candidate, '.scenario-baseline')
    prepare(candidate)
    prepare(baseline)
    const evidence = join(candidate, '.playwright/scenarios/sql-ci')
    const receipt = join(evidence, 'timings.ndjson')
    for (const warm of [false, true]) {
      if (warm)
        writeFileSync(join(evidence, 'cache.json'), JSON.stringify(cache(report('baseline'))))
      for (const checkout of [baseline, candidate]) {
        const phase = spawnSync(
          process.execPath,
          [
            script,
            'phase',
            receipt,
            'clean-check',
            checkout,
            process.execPath,
            '--eval',
            "import { assertCleanWorkspace } from './scripts/scenarios/select.mjs'; assertCleanWorkspace()",
          ],
          { encoding: 'utf8' },
        )
        assert.equal(phase.status, 0, phase.stderr)
        assert.equal(clean(checkout).status, 0)
      }
    }
    writeFileSync(join(candidate, 'sql-timings.ndjson'), '{}\n')
    const rejected = clean(candidate)
    assert.notEqual(rejected.status, 0)
    assert.match(rejected.stderr, /sql-timings.ndjson/)
  } finally {
    rmSync(directory, { recursive: true })
  }
})

test('性能计划按需加深真实 PR 历史，保持固定版本和完整累计差异', () => {
  const workflow = readFileSync('.github/workflows/scenario-performance.yml', 'utf8')
  const body = workflow.match(/Verify the pinned PR history[^]*?run: \|\n([^]*?)\n      - &classify/)[1]
  const directory = mkdtempSync(join(tmpdir(), 'sql-ci-history-'))
  const origin = join(directory, 'origin')
  const git = (cwd, args, input) => {
    const result = spawnSync('git', args, { cwd, input, encoding: 'utf8' })
    assert.equal(result.status, 0, result.stderr)
    return result.stdout.trim()
  }
  try {
    mkdirSync(origin)
    git(origin, ['init', '--quiet', '--initial-branch=main'])
    let stream = ''
    for (let index = 1; index <= 400; index++) {
      stream += `commit refs/heads/main\nmark :${index}\ncommitter Test <test@example.com> ${index} +0000\ndata 6\nchange\n`
      if (index > 1) stream += `from :${index - 1}\n`
      stream += `M 100644 inline file\ndata ${String(index).length}\n${index}\n\n`
    }
    stream += 'commit refs/heads/diverged\ncommitter Test <test@example.com> 401 +0000\ndata 6\nbranch\nfrom :270\nM 100644 inline other\ndata 1\nx\n\n'
    git(origin, ['fast-import', '--quiet'], stream)
    const head = git(origin, ['rev-parse', 'main'])
    for (const [name, baseRef, remainsShallow] of [
      ['near', 'main~129', true],
      ['deep', 'main~300', false],
      ['diverged', 'diverged', false],
    ]) {
      const checkout = join(directory, name)
      git(directory, ['clone', '--quiet', '--depth=128', '--branch=main', `file://${origin}`, checkout])
      const base = git(origin, ['rev-parse', baseRef])
      const run = (overrides = {}) =>
        spawnSync('bash', ['-c', body], {
          cwd: checkout,
          env: { ...process.env, SCENARIO_BASE: base, SCENARIO_HEAD: head, ...overrides },
          encoding: 'utf8',
        })
      const result = run()
      assert.equal(result.status, 0, result.stderr)
      assert.equal(git(checkout, ['rev-parse', '--is-shallow-repository']), String(remainsShallow))
      assert.equal(
        git(checkout, ['diff', `${base}...${head}`]),
        git(origin, ['diff', `${base}...${head}`]),
      )
      assert.equal(git(checkout, ['rev-parse', 'HEAD']), head)
      assert.notEqual(run({ SCENARIO_HEAD: base }).status, 0)
      assert.notEqual(run({ SCENARIO_BASE: 'invalid' }).status, 0)
      assert.notEqual(run({ SCENARIO_BASE: 'f'.repeat(40) }).status, 0)
    }
  } finally {
    rmSync(directory, { recursive: true, force: true })
  }
})

test('并行计划必须一致，已选执行器跳过或失败均拒绝汇总', () => {
  const workflow = readFileSync('.github/workflows/scenario-performance.yml', 'utf8')
  const gate = workflow
    .split('      - name: Verify independent plans and every selected executor')[1]
    .split('        run: |\n')[1]
    .split('      - uses: actions/checkout@v7')[0]
  const env = {
    SQL_RESULT: 'success',
    BUNDLE_RESULT: 'success',
    SQL_DOCS: 'false',
    BUNDLE_DOCS: 'false',
    SQL_PLAN: 'a'.repeat(64),
    BUNDLE_PLAN: 'a'.repeat(64),
    SQL_SELECTED: 'true',
    BUNDLE_SELECTED: 'true',
    BUNDLE_SQL_SELECTION: 'true',
    BUNDLE_BUNDLE_SELECTION: 'true',
    SQL_MEASURED: 'success',
    BUNDLE_MEASURED: 'success',
  }
  const accepts = (overrides) =>
    spawnSync('bash', ['-c', gate], { env: { ...env, ...overrides } }).status === 0
  assert.equal(accepts({}), true)
  assert.equal(
    accepts({ SQL_SELECTED: 'false', BUNDLE_SQL_SELECTION: 'false', SQL_MEASURED: 'skipped' }),
    true,
  )
  assert.equal(
    accepts({
      SQL_DOCS: 'true',
      BUNDLE_DOCS: 'true',
      SQL_PLAN: '',
      BUNDLE_PLAN: '',
      SQL_MEASURED: 'skipped',
      BUNDLE_MEASURED: 'skipped',
    }),
    true,
  )
  for (const overrides of [
    { SQL_DOCS: 'true' },
    { BUNDLE_PLAN: 'b'.repeat(64) },
    { SQL_PLAN: '', BUNDLE_PLAN: '' },
    { SQL_MEASURED: 'skipped' },
    { BUNDLE_MEASURED: 'skipped' },
    { SQL_RESULT: 'cancelled' },
    { BUNDLE_RESULT: 'failure' },
    { BUNDLE_SQL_SELECTION: 'false' },
  ]) {
    assert.equal(accepts(overrides), false, JSON.stringify(overrides))
  }
})

test('隐藏观测证据显式上传，正式artifact相对路径与汇总输入保持完整', () => {
  const workflow = readFileSync('.github/workflows/scenario-performance.yml', 'utf8')
  const sql = workflow.split('\n  sql:')[1].split('\n  bundle:')[0]
  const upload = sql.split('name: performance-sql-${{ github.run_attempt }}')[1]
  assert.match(upload, /include-hidden-files: true/)
  assert.match(upload, /candidate-sql\/sql\/report.json/)
  assert.match(upload, /baseline-sql\/sql\/report.json/)
  assert.match(upload, /\.playwright\/scenarios\/sql-ci\/timings.ndjson/)
  assert.match(upload, /\.playwright\/scenarios\/sql-ci\/shadow.json/)
  assert.ok(!sql.includes('sql-shadow-v1-'))
  assert.match(sql, /sql-shadow-v3-/)
  assert.ok(!/phase sql-timings|path: sql-shadow-cache/.test(sql))
  const directory = mkdtempSync(join(tmpdir(), 'sql-ci-artifact-'))
  try {
    const payload = {
      version: 1,
      baseline: plan.baseline,
      candidate: plan.candidate,
      revision: plan.candidate,
      files: [],
      scenarios: {},
      selected: plan.selected,
    }
    const execution = { ...payload, id: digest(payload) }
    const identity = { workflow: 'local', run: 'local', attempt: '1' }
    const write = (file, value) => {
      const path = join(directory, file)
      mkdirSync(dirname(path), { recursive: true })
      writeFileSync(path, JSON.stringify(value))
    }
    for (const side of ['baseline', 'candidate'])
      write(`${side}-sql/sql/report.json`, {
        ...report(side),
        plan: execution.id,
        ...identity,
      })
    write('.playwright/scenarios/sql-ci/shadow.json', { mode: 'shadow-only' })
    const reports = readdirSync(directory, { recursive: true })
      .filter((file) => file.endsWith('/report.json'))
      .map((file) => JSON.parse(readFileSync(join(directory, file), 'utf8')))
    const result = summarize({
      plan: execution,
      reports,
      identity,
      approved: { budgets: [], exceptions: [] },
      proposed: { budgets: [], exceptions: [] },
      date: '2026-12-31',
    })
    assert.equal(reports.length, 2)
    assert.equal(result.blocking, false)
    assert.equal(result.byCheck.sql.status, 'collected')
    const missing = summarize({
      plan: execution,
      reports: reports.filter((item) => item.side !== 'candidate'),
      identity,
      approved: { budgets: [], exceptions: [] },
      proposed: { budgets: [], exceptions: [] },
      date: '2026-12-31',
    })
    assert.equal(missing.blocking, true)
  } finally {
    rmSync(directory, { recursive: true })
  }
})
