import assert from 'node:assert/strict'
import { readFileSync, readdirSync } from 'node:fs'
import test from 'node:test'
const read = (name) => readFileSync(`.github/workflows/${name}.yml`, 'utf8')
const entry = read('pr-verification')
const required = [
  'Validate source documentation',
  'Build community',
  'Frontend Vitest result',
  'Browser or load summary',
  'Performance summary',
]

test('单一PR及merge_group入口，领域call输入一致且保留独立发布边界', () => {
  for (const file of readdirSync('.github/workflows').filter((f) => f.endsWith('.yml'))) {
    const source = read(file.slice(0, -4)),
      header = source.split('\njobs:')[0]
    if (file !== 'pr-verification.yml')
      assert.doesNotMatch(header, /^  (?:pull_request|merge_group):/m, file)
  }
  for (const [, file] of entry.matchAll(/uses: \.\/\.github\/workflows\/([\w-]+)\.yml/g)) {
    const source = read(file)
    assert.match(source, /^  workflow_call:/m, file)
    for (const field of ['ci-plan', 'ci-plan-id'])
      assert.ok(source.includes(`      ${field}:`), `${file} ${field}`)
    assert.doesNotMatch(source.split('\njobs:')[0], /github\.workflow/, file)
  }
  assert.doesNotMatch(entry, /secrets: inherit|issues: write|contents: write|id-token: write/)
  assert.doesNotMatch(entry, /uses: .*deploy-(?:apply|community|landing|workspace|press)-worker/)
  for (const file of ['deploy-api', 'deploy-press-worker', 'press-free-guard'])
    assert.ok(!entry.includes(`workflows/${file}.yml`))
})
test('五项原保护名称在顶层核销，失败与取消总是进入检查', () => {
  for (const name of required) {
    const block = entry.split(`    name: ${name}\n`)[1]?.split(/\n  [\w-]+:/)[0]
    assert.ok(block, name)
    assert.ok(block.includes('    if: always()'))
    assert.ok(block.includes('    needs: coverage'))
    assert.ok(block.includes('test "$RESULT" = success'))
    assert.doesNotMatch(block, /actions\/checkout/)
  }
  const coverage = entry.split('\n  coverage:\n')[1].split('\n  documentation-result:')[0]
  assert.ok(coverage.includes('if: always()'))
  assert.ok(coverage.includes('cmp "$RUNNER_TEMP/ci-receipt/ci-plan.json"'))
  assert.ok(coverage.includes('pr-coverage.mjs'))
})
test('planner只从固定基线读取，首次上线固定全量并保留预测对照', () => {
  const planner = entry.split('\n  backend:')[0]
  assert.ok(planner.includes('git archive "$BASE" scripts/ci/pr-plan.mjs'))
  assert.ok(planner.includes('mode=bootstrap'))
  assert.ok(planner.includes('Object.values(p.domains).some(d=>d.selected!==true)'))
  assert.ok(planner.includes('node scripts/ci/pr-shadow.mjs'))
  assert.ok(planner.includes('EXECUTION: ${{ github.sha }}'))
  assert.ok(planner.includes('HEAD: ${{ github.event.pull_request.head.sha || github.sha }}'))
})

test('统一手动验证不会进入独立发布的source_sha或deploy分支', () => {
  for (const file of [
    'deploy-api-worker',
    'deploy-edge-router',
    'deploy-assets-hub',
    'deploy-icons',
    'deploy-status-worker',
  ]) {
    const source = read(file),
      deploy = source.split('\n  deploy:')[1]
    assert.ok(deploy.includes("if: inputs.ci-plan-id == '' && ("), file)
    for (const step of source.matchAll(/if: github.event_name == 'workflow_dispatch'[^\n]*/g))
      assert.ok(step[0].includes("inputs.ci-plan-id == ''"), file)
  }
})

test('首次基线缺策略时固定完整目标，不能用全域标签掩盖少跑文件', () => {
  assert.equal(
    (entry.match(/JSON.stringify\(p.targets\)!==JSON.stringify\(targets\)/g) || []).length,
    2,
  )
  assert.equal(
    (entry.match(/JSON.stringify\(p.backendFiles\)!==JSON.stringify\(\["full-suite"\]\)/g) || [])
      .length,
    2,
  )
  const browser = entry.split('\n  browser-execution:\n')[1].split('\n  browser:')[0]
  assert.ok(browser.includes('needs: [plan, browser-plan, prepare-dev]'))
  assert.ok(!browser.includes('prepare-test'))
  const backend = entry.split('\n  backend-test:\n')[1].split('\n  backend-contracts:')[0]
  assert.ok(backend.includes('needs: [plan, prepare-test, backend-plan]'))
  assert.ok(!backend.includes('prepare-dev'))
  assert.ok(entry.includes('ci-scope: operations'))
  assert.ok(entry.includes("stage: ${{ needs.plan.outputs.browser == 'true' && 'all' || 'compile' }}"))
})

test('Browser计划先用原生安装生成GraphQL，独立汇总保留完整核销源码', () => {
  const source = read('e2e-scenarios')
  const layout = source.split('\n  layout:\n')[1].split(/\n  [\w-]+:/)[0]
  const install = layout.indexOf('run: pnpm install --frozen-lockfile')
  assert.ok(layout.includes('uses: pnpm/setup@v3'))
  assert.ok(install >= 0 && install < layout.indexOf('bun scripts/scenarios/select.mjs'))
  const summary = source.split('\n  summary:\n')[1]
  assert.doesNotMatch(summary, /sparse-checkout:/)
  assert.ok(summary.includes('uses: actions/checkout@v7'))
  assert.ok(
    readFileSync('package.json', 'utf8').includes('"postinstall": "pnpm run graphql:codegen"'),
  )
})

test('Community 统一验证构建 execution checkout，独立构建保留原身份', () => {
  const source = read('build-community')
  assert.ok(source.includes("ref: ${{ inputs.ci-plan-id != '' && github.sha || github.event.pull_request.head.sha || github.sha }}"))
  assert.ok(source.includes('VITE_GIT_COMMIT_SHA=$(git rev-parse --short HEAD)'))
  assert.ok(source.includes('run: node scripts/ci/frontend-receipt.mjs'))
})

test('后端清单与编译并行，前端扇出等待已有Browser规划且保持失败隔离', () => {
  const block = (name) => entry.split(`\n  ${name}:\n`)[1].split(/\n  [\w-]+:/)[0]
  assert.match(block('backend-plan'), /needs: plan\n/)
  assert.match(block('backend-plan'), /ci-scope: plan/)
  assert.doesNotMatch(block('backend-plan'), /prepare-test/)
  assert.match(block('backend-test'), /needs: \[plan, prepare-test, backend-plan\]/)
  assert.match(block('backend-test'), /needs.backend-plan.result == 'success'/)
  assert.match(block('backend-test'), /shared-plan: true/)
  for (const output of ['matrix', 'attempt'])
    assert.ok(block('backend-test').includes(`needs.backend-plan.outputs.${output}`))
  assert.match(block('frontend'), /needs: \[plan, browser-plan\]/)
  assert.match(block('frontend'), /!cancelled\(\) && needs.plan.result == 'success'/)
  assert.doesNotMatch(block('frontend'), /needs.browser-plan.result/)
})
