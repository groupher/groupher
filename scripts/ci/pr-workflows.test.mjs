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
