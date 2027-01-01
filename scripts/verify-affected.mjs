import { execFileSync, spawnSync } from 'node:child_process'
import { existsSync, mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'
import { parseArgs } from 'node:util'

import { changedPaths, selectionPlan, vitest } from './ci/frontend-vitest-report.mjs'

/** 根据仓库相对路径选择本地测试范围，未知输入覆盖前后端全量。 */
export function scope(files) {
  let frontend = false
  let backend = 'skip'
  for (const file of files) {
    if (file.startsWith('docs/') || file === 'README.md') continue
    if (/^(frontend|backend\/auth|infra\/dev-gateway)\//.test(file)) {
      frontend = true
    } else if (
      /^backend\/api\/(lib\/(?!support\/).+\.ex|test\/(?!support\/).+_test\.exs)$/.test(file)
    ) {
      if (backend === 'skip') backend = 'stale'
    } else if (file.startsWith('backend/api/')) {
      backend = 'full'
    } else {
      return { frontend: true, backend: 'full' }
    }
  }
  return { frontend, backend }
}

function elapsed(start) {
  return ((performance.now() - start) / 1000).toFixed(2) + 's'
}

function frontendTests(base, full, changes) {
  const args = ['run', '--maxWorkers', '2']
  if (full) return vitest(args)
  const dir = mkdtempSync(path.join(tmpdir(), 'verify-affected-'))
  try {
    const start = performance.now()
    const { files, nativeFiles, affected } = selectionPlan(base, dir, changes)
    console.log(
      '[Vitest]',
      elapsed(start),
      affected.reason,
      'native',
      nativeFiles.length,
      'selected',
      affected.files.length,
      '/',
      files.length,
    )
    if (!affected.files.length) {
      console.warn('[Vitest] No matching files, running the shared suite')
      return vitest(args)
    }
    return vitest(affected.files.length === files.length ? args : [...args, ...affected.files])
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
}

async function main() {
  const { values } = parseArgs({
    options: {
      base: { type: 'string', default: 'HEAD' },
      full: { type: 'boolean' },
      frontend: { type: 'boolean' },
      backend: { type: 'boolean' },
      testgraph: { type: 'boolean' },
      continuous: { type: 'string' },
      'no-continuous': { type: 'boolean' },
      finalize: { type: 'boolean' },
    },
  })
  const args = ['--exclude', 'skip_ci', '--seed', '42', '--max-cases', '8']
  if (values.continuous === '') throw new Error('invalid-continuous-session')
  const localBackend =
    values.backend &&
    !values.frontend &&
    values.testgraph &&
    !process.env.CI &&
    !process.env.GITHUB_ACTIONS
  const standalone = values['no-continuous']
  if (standalone && (values.continuous || values.finalize)) {
    throw new Error('--no-continuous conflicts with --continuous or --finalize')
  }
  if (values.finalize && !localBackend)
    throw new Error('--finalize requires local --backend --testgraph')
  if ((values.continuous || standalone) && !localBackend) {
    throw new Error('--continuous requires local --backend --testgraph only')
  }
  const automatic =
    localBackend && !standalone && !values.continuous && (!values.full || values.finalize)
  if (automatic) values.continuous = 'default'
  if (values.continuous) {
    const { readContinuous } = await import('./testgraph/continuous.mjs')
    const saved = readContinuous(path.resolve('.'), values.continuous)
    // 会话父基线固定；显式更改基线由执行器拒绝。
    if (saved && saved.status !== 'complete' && values.base === 'HEAD') values.base = saved.base
  }
  if (values.testgraph && values.frontend && !values.backend) {
    throw new Error('--testgraph 仅用于原生后端路径')
  }
  const base = execFileSync(
    'git',
    ['rev-parse', '--verify', '--end-of-options', values.base + '^{commit}'],
    {
      encoding: 'utf8',
    },
  ).trim()
  const files = changedPaths(base)
  const plan = scope(files)
  const both = !values.frontend && !values.backend
  const fe = (values.frontend || both) && (values.full || plan.frontend)
  const be = values.backend || (both && (values.full || plan.backend !== 'skip'))
  // Mix 的 stale 清单不代表 Git 提交区间。跨基线时保守执行完整套件。
  const historical =
    be &&
    values.base !== 'HEAD' &&
    base !== execFileSync('git', ['rev-parse', 'HEAD'], { encoding: 'utf8' }).trim()
  const fullBackend =
    values.full ||
    historical ||
    plan.backend === 'full' ||
    files.some((file) => file.startsWith('backend/api/') && !existsSync(file))
  console.log('[verify:affected]', files.length, 'changed')
  if (!fe && !be) console.log('No applicable tests')
  let status = 0
  if (fe) {
    const start = performance.now()
    console.log('[Vitest]', values.full ? 'full' : 'affected')
    status = frontendTests(base, values.full, files)
    console.log('[Vitest] total', elapsed(start))
  }
  if (be) {
    const start = performance.now()
    if (values.testgraph && !process.env.CI && !process.env.GITHUB_ACTIONS) {
      const { runDaily, runContinuousFeedback } = await import('./testgraph/daily.mjs')
      let result
      if (values.continuous) {
        const { runContinuous } = await import('./testgraph/continuous.mjs')
        result = (
          await runContinuous({
            session: values.continuous,
            automatic,
            base,
            args,
            requiresFull: Boolean(fullBackend),
            finalize: Boolean(values.finalize),
            forceFull: Boolean(values.full),
            runFeedback: runContinuousFeedback,
            runFull: ({ args, changed, base, onProgress }) =>
              runDaily(args, true, changed, base, { details: true, onProgress }),
          })
        ).exit
      } else result = await runDaily(args, Boolean(fullBackend), files, base)
      status ||= result
    } else {
      const full = fullBackend
      if (historical) console.log('[Mix] Git 基线与 HEAD 不同，执行完整套件')
      console.log('[Mix]', full ? 'full' : 'stale')
      const mixArgs = ['test', ...args]
      if (!full) mixArgs.push('--stale')
      const result = spawnSync('mix', mixArgs, { cwd: 'backend/api', stdio: 'inherit' })
      if (result.error) throw result.error
      status ||= result.status ?? 1
    }
    console.log('[Mix] total', elapsed(start))
  }
  process.exitCode = status
}

if (import.meta.main) await main()
