import assert from 'node:assert/strict'
import { spawn, spawnSync } from 'node:child_process'
import { mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import test from 'node:test'

const runtime = process.env.BROWSER_RESOURCE_RUNTIME ?? process.execPath
const script = fileURLToPath(new URL('./browser-comparison.mjs', import.meta.url))

for (const code of [0, 7]) {
  test(`资源采样保留子进程退出码 ${code}`, () => {
    const cwd = mkdtempSync(join(tmpdir(), 'browser-resources-'))
    try {
      const result = spawnSync(
        runtime,
        [script, 'run', '--', runtime, '-e', `process.exit(${code})`],
        {
          cwd,
          encoding: 'utf8',
          timeout: 10_000,
          env: {
            ...process.env,
            BROWSER_COMPARISON: 'true',
            GITHUB_STEP_SUMMARY: join(cwd, 'summary.md'),
          },
        },
      )
      assert.equal(result.status, code, result.stderr)
      const report = JSON.parse(readFileSync(join(cwd, 'full-e2e/browser-resources.json')))
      assert.match(readFileSync(join(cwd, 'summary.md'), 'utf8'), /counterDeltas/)
      assert.equal(report.outcome.code, code)
      assert.equal(report.samples.length, 2)
      assert.equal(report.intervalMs, 5_000)
      assert.ok(report.samples.every((sample) => Number.isFinite(sample.timestampMs)))
    } finally {
      rmSync(cwd, { recursive: true, force: true })
    }
  })
}

test('资源文件写入失败不覆盖业务失败', () => {
  const cwd = mkdtempSync(join(tmpdir(), 'browser-resources-'))
  try {
    const result = spawnSync(
      runtime,
      [
        script,
        'run',
        '--',
        runtime,
        '-e',
        "require('node:fs').writeFileSync('full-e2e', 'blocked'); process.exit(9)",
      ],
      { cwd, encoding: 'utf8', timeout: 10_000 },
    )
    assert.equal(result.status, 9, result.stderr)
    assert.match(result.stderr, /资源诊断不可用/)
  } finally {
    rmSync(cwd, { recursive: true, force: true })
  }
})

test('终止信号转发给业务进程并结束采样', { timeout: 10_000 }, async () => {
  const cwd = mkdtempSync(join(tmpdir(), 'browser-resources-'))
  const child = spawn(
    runtime,
    [script, 'run', '--', runtime, '-e', "console.log('ready'); setInterval(() => {}, 1000)"],
    { cwd, stdio: ['ignore', 'pipe', 'pipe'] },
  )
  try {
    const exited = new Promise((resolve) => child.once('exit', (code) => resolve(code)))
    await new Promise((resolve, reject) => {
      child.stdout.once('data', resolve)
      child.once('error', reject)
    })
    child.kill('SIGTERM')
    assert.equal(await exited, 143)
    const report = JSON.parse(readFileSync(join(cwd, 'full-e2e/browser-resources.json')))
    assert.ok(report.outcome.signal === 'SIGTERM' || report.outcome.code === 143)
  } finally {
    child.kill('SIGKILL')
    rmSync(cwd, { recursive: true, force: true })
  }
})
