import assert from 'node:assert/strict'
import { readFileSync, mkdtempSync, mkdirSync, writeFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { spawnSync } from 'node:child_process'
import test from 'node:test'

const workflow = readFileSync('.github/workflows/e2e-scenarios.yml', 'utf8')
const expression = workflow.match(/SCENARIO_E2E_WORKERS: \$\{\{ (.+) \}\}/)[1]
// 此表达式只使用 GitHub 与 JavaScript 相同的布尔/属性运算。
const workers = new Function('github', 'inputs', `return (${expression})`)
for (const [event, inputs, expected] of [
  ['pull_request', {}, '2'],
  ['pull_request', { ssr_only: true }, '1'],
  ['pull_request', { load_only: true }, '1'],
  ['workflow_dispatch', { e2e_workers: '1' }, '1'],
  ['workflow_dispatch', { e2e_workers: '2' }, '2'],
  ['workflow_call', {}, '1'],
  ['push', {}, '1'],
]) {
  test(`${event} ${JSON.stringify(inputs)} 使用 ${expected} worker`, () => {
    assert.equal(workers({ event_name: event }, inputs), expected)
  })
}

test('PR 与手动 full-e2e 都校验原生报告 worker 和版本身份', () => {
  const body = workflow.match(/if \[ "\$SSR_ONLY" != true \]; then\n\s+bun -e '([\s\S]*?)'\n\s+fi/)[1]
  const root = mkdtempSync(join(tmpdir(), 'fullstack-workers-'))
  try {
    mkdirSync(join(root, 'full-e2e/e2e'), { recursive: true })
    writeFileSync(join(root, 'scenario-plan.json'), JSON.stringify({ id: 'plan' }))
    for (const [report, expectedStatus] of [
      [{ workers: 2, commit: 'head', plan: 'plan' }, 0],
      [{ workers: 1, commit: 'head', plan: 'plan' }, 1],
      [{ workers: 2, commit: 'wrong', plan: 'plan' }, 1],
      [{ workers: 2, commit: 'head', plan: 'wrong' }, 1],
    ]) {
      writeFileSync(join(root, 'full-e2e/e2e/report.json'), JSON.stringify(report))
      const result = spawnSync(process.execPath, ['-e', body], {
        cwd: root,
        env: { ...process.env, SCENARIO_E2E_WORKERS: '2', SCENARIO_HEAD: 'head' },
      })
      assert.equal(result.status, expectedStatus)
    }
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})
