import assert from 'node:assert/strict'
import { execFileSync, spawnSync } from 'node:child_process'
import { readFileSync, mkdtempSync, symlinkSync, existsSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import test from 'node:test'

import { digest } from '../verification/plan.mjs'
import { auditCoverage, jobMapping } from './pr-coverage.mjs'
import {
  classify,
  releaseBoundaryKnown,
  parseChanges,
  makePlan,
  verifyPlan,
  domains,
} from './pr-plan.mjs'
const sha = (x) => x.repeat(40)
const change = (...paths) => paths.map((p) => ({ status: 'M', paths: [p] }))
const plan = (changes, options = {}) =>
  makePlan({
    base: sha('a'),
    head: sha('b'),
    execution: sha('c'),
    tree: sha('d'),
    mergeBase: sha('e'),
    policy: sha('a'),
    changes,
    ...options,
  })
const selected = (p) =>
  Object.entries(p.domains)
    .filter(([, v]) => v.selected)
    .map(([k]) => k)

test('累计双侧变更保留删除、重命名及包含换行的文件身份', () => {
  assert.deepEqual(
    parseChanges('R100\0docs/old.md\0frontend/core/source.ts\0D\0docs/line\n.md\0'),
    [
      { status: 'R100', paths: ['docs/old.md', 'frontend/core/source.ts'] },
      { status: 'D', paths: ['docs/line\n.md'] },
    ],
  )
  assert.equal(
    classify(parseChanges('R100\0docs/old.md\0frontend/core/source.ts\0')).domains.frontend
      .selected,
    true,
  )
  assert.throws(() => parseChanges('R100\0only-one\0'))
})
test('文档、独立原生测试和工具归属分别选择，未知或公共输入全量', () => {
  assert.deepEqual(selected(plan(change('docs/feature/test.md'))), ['documentation', 'graphql'])
  assert.deepEqual(selected(plan(change('backend/api/test/unit/new_test.exs'))), [
    'documentation',
    'backend',
    'graphql',
  ])
  assert.deepEqual(selected(plan(change('frontend/community/src/query/new.test.ts'))), [
    'documentation',
    'frontend',
    'vitest',
    'graphql',
  ])
  assert.deepEqual(selected(plan(change('local/dev-hub/src/ui/report.tsx'))), [
    'documentation',
    'graphql',
    'devhub',
  ])
  for (const p of [
    'scripts/unknown.mjs',
    '.github/workflows/documentation.yml',
    'packages/unknown/runtime.ts',
  ])
    assert.equal(selected(plan(change(p))).length, domains.length)
})
test('首次上线、缺证和手动全量不能由PR候选策略授权免检', () => {
  assert.equal(
    selected(plan(change('docs/feature/test.md'), { trusted: false })).length,
    domains.length,
  )
  assert.equal(selected(plan([], {})).length, domains.length)
  assert.equal(
    selected(plan(change('docs/feature/test.md'), { forceFull: true })).length,
    domains.length,
  )
})
test('计划摘要、执行身份及语义选择都核验，重签错误免检也拒绝', () => {
  const p = plan(change('docs/feature/test.md'))
  assert.equal(verifyPlan(p), p)
  assert.throws(() => verifyPlan({ ...p, execution: sha('f') }))
  const { id, ...payload } = p
  payload.domains.backend = { selected: true, reason: 'custom' }
  assert.throws(() => verifyPlan({ ...payload, id: digest(payload) }))
})
const identity = (p) => ({ planId: p.id, execution: p.execution, head: p.head, base: p.base })
const results = (p) =>
  Object.fromEntries([
    ['plan', { result: 'success' }],
    ...Object.entries(jobMapping).flatMap(([d, jobs]) =>
      jobs.map((j) => [j, { result: p.domains[d].selected ? 'success' : 'skipped' }]),
    ),
  ])
test('合法不涉及通过，必需任务取消/失败/缺失与版本漂移全部失败', () => {
  const p = plan(change('docs/feature/test.md')),
    n = results(p)
  assert.equal(auditCoverage(p, n, [], identity(p)).success, true)
  for (const result of ['cancelled', 'failure', 'skipped', undefined])
    assert.equal(
      auditCoverage(p, { ...n, documentation: { result } }, [], identity(p)).success,
      false,
    )
  assert.equal(auditCoverage(p, n, [], { ...identity(p), head: sha('f') }).success, false)
  assert.equal(
    auditCoverage(p, { ...n, backend: { result: 'success' } }, [], identity(p)).success,
    false,
  )
})
test('领域成功仍必须有实际原生身份收据，不接受缺失、重复或外来收据', () => {
  const p = plan(change('backend/api/test/unit/test_test.exs')),
    n = results(p)
  const r = {
    domain: 'backend',
    planId: p.id,
    execution: p.execution,
    head: p.head,
    files: ['test/unit/test_test.exs'],
    shards: ['db-1'],
  }
  assert.equal(auditCoverage(p, n, [r], identity(p)).success, true)
  for (const rs of [[], [r, r], [{ ...r, files: [] }], [{ ...r, planId: 'foreign' }]])
    assert.equal(auditCoverage(p, n, rs, identity(p)).success, false)
})
test('普通失败重跑只复用同run同计划旧成功，平台新失败仍失败', () => {
  const p = plan(change('backend/api/test/unit/test_test.exs')),
    n = results(p)
  const r = {
    domain: 'backend',
    planId: p.id,
    execution: p.execution,
    head: p.head,
    files: ['test/unit/test_test.exs'],
    shards: ['db-1'],
    run: '42',
    attempt: '1',
  }
  const current = { ...identity(p), run: '42', attempt: '2' }
  assert.equal(auditCoverage(p, n, [r], current).success, true)
  assert.equal(
    auditCoverage(p, { ...n, backend: { result: 'failure' } }, [r], current).success,
    false,
  )
  assert.equal(auditCoverage(p, n, [{ ...r, run: '41' }], current).success, false)
  assert.equal(auditCoverage(p, n, [{ ...r, attempt: '3' }], current).success, false)
})

test('生产输入按实际领域和Docker闭包选择，独立应用只构建本应用', () => {
  const backend = plan(change('backend/api/lib/groupher_server/cms/write.ex'))
  for (const d of ['backend', 'release', 'performance', 'browser', 'e2e', 'graphql'])
    assert.equal(backend.domains[d].selected, true)
  for (const d of ['frontend', 'builds', 'workers', 'vitest', 'icons'])
    assert.equal(backend.domains[d].selected, false)
  const tool = plan(change('backend/api/scripts/check_layout.exs'))
  assert.equal(tool.domains.release.selected, false)
  const seed = plan(change('backend/api/scripts/production_seed.sh'))
  assert.equal(seed.domains.release.selected, true)
  const devConfig = plan(change('backend/api/config/dev.exs'))
  assert.equal(devConfig.domains.release.selected, false)
  const prodConfig = plan(change('backend/api/config/runtime.exs'))
  assert.equal(prodConfig.domains.release.selected, true)
  const app = plan(change('frontend/community/src/routes/home.tsx'))
  assert.deepEqual(app.buildTargets, ['community'])
  assert.equal(app.domains.backend.selected, false)
  assert.equal(app.domains.release.selected, false)
  const core = plan(change('frontend/core/lib/links.ts'))
  assert.deepEqual(core.buildTargets, ['apply', 'community', 'landing', 'workspace'])
  const press = plan(change('backend/press/src/index.ts'))
  assert.deepEqual(press.buildTargets, ['press'])
  assert.equal(press.domains.workers.selected, false)
})

test('Docker COPY闭包失效时不沿用旧发布免检', () => {
  const source = readFileSync('backend/api/Dockerfile', 'utf8')
  assert.equal(releaseBoundaryKnown(source), true)
  assert.equal(
    releaseBoundaryKnown(source + '\nCOPY scripts/new_runtime.sh /app/bin/new_runtime\n'),
    false,
  )
})

test('生产GraphQL闭包不能被文档扫描模式吞掉SDL及预算回放', () => {
  for (const file of [
    'backend/api/lib/groupher_server/cms/write.ex',
    'frontend/community/src/routes/home.tsx',
    'frontend/core/query/article.ts',
  ])
    assert.equal(plan(change(file)).graphqlRuntime, true)
  for (const file of [
    'docs/feature/test.md',
    'backend/api/test/unit/safe_test.exs',
    'frontend/community/src/query/safe.test.ts',
  ])
    assert.equal(plan(change(file)).graphqlRuntime, false)
})

test('路由公共包沿实际Core/Auth/Edge消费者扩展验证', () => {
  const p = plan(change('packages/route-contract/src/index.ts'))
  for (const d of [
    'route',
    'edge',
    'apiworker',
    'frontend',
    'vitest',
    'browser',
    'e2e',
    'performance',
    'typecheck',
  ])
    assert.equal(p.domains[d].selected, true)
  assert.deepEqual(p.buildTargets, ['apply', 'community', 'landing', 'workspace'])
  assert.equal(p.domains.release.selected, false)
})

test('Icons公共源覆盖所有前端构建及边缘消费者', () => {
  const p = plan(change('frontend/icons/distribution/paths.ts'))
  for (const d of [
    'icons',
    'iconsrelease',
    'edge',
    'apiworker',
    'frontend',
    'vitest',
    'browser',
    'e2e',
    'performance',
  ])
    assert.equal(p.domains[d].selected, true)
  assert.deepEqual(p.buildTargets, ['apply', 'community', 'landing', 'workspace'])
})

test('受信策略复制到临时别名路径仍执行CLI，不会静默空成功', () => {
  const dir = mkdtempSync(join(tmpdir(), 'groupher-planner-cli-'))
  try {
    const alias = join(dir, 'policy.mjs'),
      out = join(dir, 'plan.json')
    symlinkSync(resolve('scripts/ci/pr-plan.mjs'), alias)
    const head = execFileSync('git', ['rev-parse', 'HEAD'], { encoding: 'utf8' }).trim()
    const result = spawnSync(
      process.execPath,
      [alias, 'create', '.', head, head, head, out, head, 'bootstrap'],
      { encoding: 'utf8', env: { ...process.env, GITHUB_OUTPUT: '' } },
    )
    assert.equal(result.status, 0, result.stderr)
    assert.equal(existsSync(out), true, 'CLI必须实际生成计划')
    assert.equal(verifyPlan(JSON.parse(readFileSync(out))).mode, 'full')
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})
