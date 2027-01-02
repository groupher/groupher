import assert from 'node:assert/strict'
import { mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { spawnSync } from 'node:child_process'
import test from 'node:test'
const script = new URL('./frontend-targets.mjs', import.meta.url)
const run = (mode, plan) => {
  const folder = mkdtempSync(join(tmpdir(), 'frontend-targets-'))
  try {
    const output = join(folder, 'output')
    const result = spawnSync(process.execPath, [script.pathname, mode], {
      encoding: 'utf8',
      env: { ...process.env, GITHUB_OUTPUT: output, CI_PLAN: plan ? JSON.stringify(plan) : '' },
    })
    return {
      ...result,
      output:
        result.status === 0
          ? Object.fromEntries(
              readFileSync(output, 'utf8')
                .trim()
                .split('\n')
                .map((line) => {
                  const index = line.indexOf('=')
                  return [line.slice(0, index), line.slice(index + 1)]
                }),
            )
          : null,
    }
  } finally {
    rmSync(folder, { recursive: true, force: true })
  }
}
test('受信Landing计划只展开Landing质量与独立浏览器入口', () => {
  const plan = { targets: { frontend: ['landing'], reactDoctor: ['landing'], e2e: ['landing'] } }
  const quality = run('quality', plan)
  assert.equal(quality.status, 0)
  assert.deepEqual(
    JSON.parse(quality.output.targets).include.map(({ target }) => target),
    ['landing'],
  )
  assert.deepEqual(run('e2e', plan).output, {
    workspace: 'false',
    landing: 'true',
    auth: 'false',
    shared: 'false',
  })
})
test('缺目标或未知目标不能空绿；独立空输入保留全部原生入口', () => {
  assert.notEqual(run('quality', { targets: {} }).status, 0)
  assert.notEqual(run('e2e', { targets: { e2e: ['unknown'] } }).status, 0)
  assert.deepEqual(run('e2e').output, {
    workspace: 'true',
    landing: 'true',
    auth: 'true',
    shared: 'false',
  })
})
